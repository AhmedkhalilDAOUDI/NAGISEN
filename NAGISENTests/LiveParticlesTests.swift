import Metal
import SwiftUI
import XCTest
@testable import NAGISEN

@MainActor final class LiveParticlesTests: XCTestCase {
    private let field = ParticleField.shared
    private let stillKey = "nagisen.stillArtwork"
    private var savedStill: Any?
    private var window: UIWindow?

    override func setUp() async throws {
        savedStill = UserDefaults.standard.object(forKey: stillKey)
        UserDefaults.standard.set(false, forKey: stillKey)
        for _ in 0..<200 where field.renderer == nil { try await pause(0.05) }
        XCTAssertNotNil(field.renderer, "The shader must compile")
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        field.travel(to: 0, animated: false)
        UserDefaults.standard.set(savedStill, forKey: stillKey)
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    /// Puts a view on the real screen.
    private func show(_ view: some View) throws -> UIWindow {
        window?.isHidden = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        self.window = window
        return window
    }

    private func particles(in view: UIView) -> [ParticleView] {
        (view as? ParticleView).map { [$0] } ?? view.subviews.flatMap(particles)
    }

    private func pixels(_ image: CGImage?) throws -> [UInt8] {
        let image = try XCTUnwrap(image)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    private func picture(of window: UIWindow) throws -> [UInt8] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return try pixels(UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }.cgImage)
    }

    /// The largest step any colour takes between two pictures, out of 255.
    private func change(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) } }

    // MARK: Motion

    /// No form may be a picture that is only moved about: take away the best shift, turn and zoom, and its
    /// grains must still have gone their own ways.
    func testEveryFormMovesGrainByGrain() throws {
        let renderer = try XCTUnwrap(field.renderer)
        let library = try renderer.device.makeLibrary(source: ParticleRenderer.source + """
        kernel void whereabouts(uint id [[thread_position_in_grid]], const device Grain *grains [[buffer(0)]],
                                constant Frame &f [[buffer(1)]], const device Fold *folds [[buffer(2)]],
                                const device float2 *flow [[buffer(3)]], device float2 *at [[buffer(4)]]) {
            at[id] = place(id, grains[id], f, folds, flow).at;
        }
        """, options: nil)
        let pipeline = try renderer.device.makeComputePipelineState(function: XCTUnwrap(library.makeFunction(name: "whereabouts")))

        /// Every grain's place in widths of its canvas.
        func grains(_ form: Afterglow.Form, at time: Double) throws -> [SIMD2<Double>] {
            let weave = try XCTUnwrap(renderer.weaves[form.look.weave])
            let height = form == .filament ? 840 / 786 : form.look.aspect
            var frame = ParticleRenderer.frame(form, at: time)
            (frame.count, frame.width, frame.height, frame.points) = (Int32(weave.count), 786, Float(786 * height), 2)
            let places = try XCTUnwrap(renderer.device.makeBuffer(length: weave.count * 8, options: .storageModeShared))
            let commands = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(commands.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBytes(&frame, length: MemoryLayout<ParticleRenderer.Frame>.stride, index: 1)
            for (index, buffer) in [(0, weave.buffer), (2, renderer.folds), (3, renderer.flow), (4, places)] {
                encoder.setBuffer(buffer, offset: 0, index: index)
            }
            encoder.dispatchThreads(MTLSize(width: weave.count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            let found = places.contents().bindMemory(to: SIMD2<Float>.self, capacity: weave.count)
            return (0..<weave.count).map { SIMD2(Double(found[$0].x) / 2, Double(found[$0].y) / 2 * height) }
        }
        /// How far the middle grain went by itself, after the best shift, turn and zoom of the whole picture.
        func ownWay(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> Double {
            let from = a.reduce(.zero, +) / Double(a.count), to = b.reduce(.zero, +) / Double(b.count)
            func turned(_ p: SIMD2<Double>, _ by: SIMD2<Double>) -> SIMD2<Double> { SIMD2(by.x * p.x - by.y * p.y, by.x * p.y + by.y * p.x) }
            var turn = SIMD2<Double>.zero, size = 0.0
            for (p, q) in zip(a, b).map({ ($0 - from, $1 - to) }) {
                turn += turned(q, SIMD2(p.x, -p.y))
                size += (p * p).sum()
            }
            let left = zip(a, b).map { p, q -> Double in
                let rest = q - to - turned(p - from, turn / size)
                return (rest * rest).sum().squareRoot()
            }
            return left.sorted()[left.count / 2]
        }

        for form in Afterglow.Form.allCases {
            let a = try grains(form, at: 6), own = ownWay(a, try grains(form, at: 8))
            print("GRAINS \(form) \(String(format: "%.4f", own))")
            XCTAssertGreaterThan(own, 0.02, "\(form) only moves as a whole")
            XCTAssertEqual(a, try grains(form, at: 6), "\(form): a moment is always the same picture")
            // The measure itself: a plate that is shifted, turned and zoomed scores nothing.
            XCTAssertLessThan(ownWay(a, a.map { SIMD2(0.9 * $0.x - 0.4 * $0.y + 0.1, 0.4 * $0.x + 0.9 * $0.y) }), 1e-9)
        }
    }

    // MARK: Stillness

    func testArtworkIsAliveByDefaultAndStillForEitherPreference() async throws {
        let forms = Afterglow.Form.allCases.filter { $0 != .filament }
        for (name, reduceMotion, keepStill) in [("neither", false, false), ("Reduce Motion", true, false), ("Keep artwork still", false, true)] {
            UserDefaults.standard.set(keepStill, forKey: stillKey)
            let window = try show(ZStack {
                NagisenBackdrop()
                LazyVGrid(columns: [GridItem(), GridItem()]) {
                    ForEach(forms, id: \.self) { Afterglow($0).frame(height: 90) }
                }
            }.environment(\._accessibilityReduceMotion, reduceMotion))
            try await pause(0.8)
            let views = particles(in: window), before = views.map(\.drawn), first = try picture(of: window)
            try await pause(0.6)
            let after = views.map(\.drawn), moved = change(first, try picture(of: window))
            if reduceMotion || keepStill {
                XCTAssertEqual(views.count, 1, "\(name): the forms rest as plates, and only the filament keeps a frame")
                XCTAssertEqual(before, after, "\(name): nothing is drawn again")
                // iOS rounds the plates' blending by a step or two from one snapshot to the next.
                XCTAssertLessThanOrEqual(moved, 3, "\(name): nothing on the screen changes")
            } else {
                XCTAssertEqual(views.count, forms.count + 1)
                XCTAssertTrue(zip(before, after).allSatisfy { $1 > $0 + 0.3 }, "every form keeps being drawn")
                XCTAssertGreaterThan(moved, 60, "and it shows")
            }
        }
    }

    // MARK: Continuity

    private final class Turn: ObservableObject { @Published var page = 0 }

    private struct Pages: View {
        @ObservedObject var turn: Turn
        var body: some View {
            ZStack {
                NagisenBackdrop(under: true)
                // The second page stands aside, as one does in the middle of a swipe.
                NagisenBackdrop().id(turn.page).offset(x: turn.page == 0 ? 0 : 90, y: turn.page == 0 ? 0 : -40)
            }
        }
    }

    func testFilamentCarriesOnFromPageToPage() async throws {
        let turn = Turn()
        field.travel(to: 0, animated: false)
        let window = try show(Pages(turn: turn))
        try await pause(0.4)
        let old = try XCTUnwrap(particles(in: window).first { !$0.under })

        turn.page = 1
        field.travel(to: 1)
        var time = field.time, section = field.section
        for _ in 0..<90 {
            try await pause(1 / 60)
            XCTAssertGreaterThanOrEqual(field.time, time, "the clock never restarts")
            XCTAssertLessThan(abs(field.section - section), 0.35, "it travels and never jumps")
            XCTAssertLessThan(field.section, 1.02)
            (time, section) = (field.time, field.section)
        }
        XCTAssertEqual(section, 1, accuracy: 0.01)

        let new = try XCTUnwrap(particles(in: window).first { !$0.under })
        XCTAssertFalse(new === old, "the page really was replaced")
        XCTAssertEqual(new.drawn, field.time, accuracy: 0.2, "the new page shows the same moment")
        let screen = window.bounds
        let band = CGRect(x: 0, y: screen.height - ParticleView.band, width: screen.width, height: ParticleView.band)
        for view in particles(in: window) {
            let canvas = try XCTUnwrap(view.layer.sublayers?.first), found = view.layer.convert(canvas.frame, to: window.layer)
            XCTAssertEqual(found.minX, band.minX, accuracy: 1, "the filament belongs to the screen, not to its page")
            XCTAssertEqual(found.minY, band.minY, accuracy: 1)
            XCTAssertEqual(found.size, band.size)
        }
    }

    // MARK: Rest

    private final class Covers: ObservableObject {
        @Published var sheet = false
        @Published var cover = false
        @Published var veil = false
    }

    private struct Covered: View {
        @ObservedObject var covers: Covers
        var body: some View {
            ZStack { NagisenBackdrop(); Afterglow(.ring).frame(height: 200) }
                .sheet(isPresented: $covers.sheet) { Theme.paper }
                .fullScreenCover(isPresented: $covers.cover) { Theme.paper.ignoresSafeArea() }
                .fullScreenCover(isPresented: $covers.veil) { Color.clear.presentationBackground(.black.opacity(0.5)) }
        }
    }

    func testGrainsRestWhileNobodyCanSeeThem() async throws {
        let covers = Covers(), window = try show(Covered(covers: covers))
        try await pause(0.5)
        let views = particles(in: window)
        XCTAssertEqual(views.count, 2)

        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        try await pause(0.1)
        let stopped = field.time, last = views.map(\.drawn)
        try await pause(0.5)
        XCTAssertEqual(field.time, stopped, "the clock waits with the app")
        XCTAssertEqual(views.map(\.drawn), last)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await pause(0.2)
        XCTAssertGreaterThan(field.time, stopped)
        XCTAssertLessThan(field.time, stopped + 0.4, "and goes on from where it was")

        for (name, cover) in [("sheet", \Covers.sheet), ("full-screen page", \.cover)] {
            covers[keyPath: cover] = true
            try await pause(1)
            let hidden = views.map(\.drawn)
            try await pause(0.4)
            XCTAssertEqual(views.map(\.drawn), hidden, "nothing is drawn behind a \(name)")
            covers[keyPath: cover] = false
            try await pause(1)
            XCTAssertTrue(zip(hidden, views.map(\.drawn)).allSatisfy { $1 > $0 + 0.5 }, "and it is alive again after a \(name)")
        }

        covers.veil = true
        try await pause(1)
        XCTAssertNotNil(window.rootViewController?.presentedViewController)
        let veiled = views.map(\.drawn)
        try await pause(0.4)
        XCTAssertTrue(zip(veiled, views.map(\.drawn)).allSatisfy { $1 > $0 + 0.2 }, "a page that shows through its cover stays alive")
        window.rootViewController?.dismiss(animated: false)
    }

    // MARK: Legibility and exports

    /// Small text lies over the filament, so no patch the size of a letter may cost it its contrast.
    func testFilamentLeavesTextReadable() throws {
        let renderer = try XCTUnwrap(field.renderer), width = 786, height = Int(ParticleView.band) * 2
        let plan = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        plan.usage = [.renderTarget]
        plan.storageMode = .shared
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: plan))
        let linear = (0..<256).map { value -> Double in
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: Int, _ g: Int, _ b: Int) -> Double { 0.2126 * linear[r] + 0.7152 * linear[g] + 0.0722 * linear[b] }

        for (dark, paper) in [(true, [28, 27, 30]), (false, [249, 247, 242])] {
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            let muted = CIColor(color: UIColor(Theme.muted).resolvedColor(with: traits))
            let text = luminance(Int(muted.red * 255 + 0.5), Int(muted.green * 255 + 0.5), Int(muted.blue * 255 + 0.5))
            var worst = 21.0
            for (time, section) in [(4.0, 0.0), (47, 3)] {
                let commands = try XCTUnwrap(renderer.queue.makeCommandBuffer())
                renderer.draw(.filament, at: time, section: section, points: 2, dark: dark, to: target, with: commands)
                commands.commit()
                commands.waitUntilCompleted()
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                target.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                for y in stride(from: 0, to: height - 7, by: 8) {
                    for x in stride(from: 0, to: width - 7, by: 8) {
                        var sum = 0.0
                        for row in y..<y + 8 {
                            for i in stride(from: (row * width + x) * 4, to: (row * width + x + 8) * 4, by: 4) {
                                let keep = 255 - Int(pixels[i + 3])
                                func over(_ channel: Int, _ page: Int) -> Int { min(255, Int(pixels[i + channel]) + (page * keep + 127) / 255) }
                                sum += luminance(over(2, paper[0]), over(1, paper[1]), over(0, paper[2]))
                            }
                        }
                        let page = sum / 64
                        worst = min(worst, (max(text, page) + 0.05) / (min(text, page) + 0.05))
                    }
                }
            }
            print("CONTRAST dark \(dark) \(String(format: "%.2f", worst))")
            XCTAssertGreaterThan(worst, 4.48, "small text over the filament, dark \(dark)")
        }
    }

    /// An image can't hold live grains, so a card is exported with the plate it was approved with.
    func testExportedCardsKeepTheApprovedRibbon() throws {
        func export(_ view: some View) throws -> [UInt8] {
            try pixels(ImageRenderer(content: view.frame(width: 360, height: 450).environment(\.colorScheme, .dark)).cgImage)
        }
        func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
        }
        let paper = Color(red: 0.11, green: 0.106, blue: 0.117)
        let approved = try export(paper.overlay(alignment: .bottomTrailing) {
            Image("GlowRibbon").resizable().scaledToFit().blendMode(.screen).opacity(0.42)
        })
        let card = try export(CardBackground(photo: nil).environment(\.exportsStill, true))
        XCTAssertLessThan(difference(card, approved), 0.1)
        XCTAssertGreaterThan(difference(card, try export(paper)), 1, "the ribbon is on the card")
    }
}
