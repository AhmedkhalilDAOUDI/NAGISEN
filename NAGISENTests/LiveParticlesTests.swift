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

    func testLegibilityModesBlockBackgroundBleedInBothAppearances() async throws {
        for scheme in [ColorScheme.light, .dark] {
            for reduce in [true, false] {
                let window = try show(ZStack {
                    HStack(spacing: 0) { Color.red; Color.blue }
                    Color.clear.frame(width: 250, height: 160).nagisenGlass(in: Capsule())
                }
                .environment(\.colorScheme, scheme)
                .environment(\._colorSchemeContrast, reduce ? .standard : .increased)
                .environment(\._accessibilityReduceTransparency, reduce))
                try await pause(0.28)
                let data = try picture(of: window)
                let width = Int(window.bounds.width)
                let center = width * (Int(window.bounds.height) / 2) + width / 2
                func rgb(_ offset: Int) -> [UInt8] {
                    let start = (center + offset) * 4
                    return Array(data[start..<(start + 3)])
                }
                XCTAssertGreaterThan(change(rgb(-155), rgb(155)), 120)
                XCTAssertLessThan(change(rgb(-55), rgb(55)), 3, "Background should be opaque in \(scheme), reduce transparency \(reduce)")
            }
        }
    }

    private struct LaunchHost: View {
        var body: some View {
            NavigationStack {
                ScrollView {
                    Afterglow(.ring)
                        .anchorPreference(key: DashboardRingBounds.self, value: .bounds) { $0 }
                        .frame(width: 250, height: 250)
                        .padding(.top, 74)
                }
            }
            .modifier(LivingOrbLaunch(dashboardVisible: true))
        }
    }

    #if NAGISEN_NO_ICLOUD
    func testPersonalTeamLaunchNeverConnectsToCloudKit() async {
        let cloud = CommunityCloud()
        for _ in 0..<2 {
            await cloud.connect()
            XCTAssertFalse(cloud.accountReady)
            XCTAssertEqual(cloud.accountMessage, "iCloud isn’t available in this test build.")
        }
    }
    #endif

    func testFormationHasContinuousTravelAndStopsAtRing() {
        let samples = (0...200).map { ParticleView.formation(start: 10, now: 10 + Double($0)/100) }
        XCTAssertEqual(samples.first, 0)
        XCTAssertEqual(samples.last, 1)
        XCTAssertEqual(samples[98], 0.5, accuracy: 0.001)
        for (x,y) in zip(samples,samples.dropFirst()) {
            XCTAssertGreaterThanOrEqual(y,x)
            XCTAssertLessThan(y-x,0.01)
        }
        XCTAssertEqual(ParticleView.formation(start: nil, now: 99),1)
    }

    func testCornerMarkUsesSmallMovingSurfaceAndHonorsReducedMotion() async throws {
        let mark = Afterglow(.ring, miniature: true).frame(width: 16, height: 16)
        let root = try show(mark)
        try await pause(0.35)
        let view = try XCTUnwrap(particles(in: root).first)
        XCTAssertTrue(view.miniature)
        let t = view.drawn
        try await pause(0.45)
        XCTAssertGreaterThan(view.drawn,t)
        let quiet = try show(mark.environment(\._accessibilityReduceMotion,true))
        try await pause(0.25)
        XCTAssertTrue(particles(in: quiet).isEmpty)
    }

    func testLaunchHandsTheMovingRingToTheDashboard() async throws {
        let window = try show(LaunchHost())
        try await pause(0.45)
        let views = particles(in: window).sorted { $0.bounds.width < $1.bounds.width }
        XCTAssertEqual(views.count, 2)
        let mark = try XCTUnwrap(views.first)
        let dashboard = try XCTUnwrap(views.last)
        let first = mark.drawn
        let original = mark.convert(mark.bounds, to: window)
        XCTAssertLessThan(original.width, dashboard.bounds.width)
        try await pause(0.5)
        XCTAssertGreaterThan(mark.drawn, first)
        XCTAssertEqual(mark.drawn, dashboard.drawn, accuracy: 0.05)
        try await pause(1.62)
        XCTAssertTrue(mark.window === window)
        let landed = mark.convert(mark.bounds, to: window)
        let target = dashboard.convert(dashboard.bounds, to: window)
        XCTAssertEqual(landed.midX, target.midX, accuracy: 1)
        XCTAssertEqual(landed.midY, target.midY, accuracy: 1)
        XCTAssertEqual(landed.width, target.width, accuracy: 1)
        XCTAssertGreaterThan(abs(landed.midY - original.midY), 5)
        try await pause(0.55)
        let survivors = particles(in: window)
        XCTAssertEqual(survivors.count, 1)
        XCTAssertTrue(survivors.first === dashboard)
        XCTAssertGreaterThan(dashboard.drawn, mark.drawn)
    }

    func testLaunchSkipsQuietAndReducedMotionAndDoesNotReplay() async throws {
        for reduce in [true, false] {
            UserDefaults.standard.set(!reduce, forKey: stillKey)
            let window = try show(LaunchHost().environment(\._accessibilityReduceMotion, reduce))
            try await pause(0.25)
            XCTAssertTrue(particles(in: window).isEmpty)
            if !reduce {
                UserDefaults.standard.set(false, forKey: stillKey)
                try await pause(0.3)
                XCTAssertEqual(particles(in: window).count, 1, "Only the Dashboard should start moving")
            }
        }
    }

    func testReversingAcrossOriginKeepsTheSameRibbon() async throws {
        let nav = SectionNavigation()
        nav.select(.workouts, reduceMotion: true)
        let window = try show(TestPager(navigation: nav))
        try await pause(0.25)
        let ribbon = try XCTUnwrap(particles(in: window).first(where: \.isRibbon))
        XCTAssertTrue(nav.begin(.hyrox, sign: -1))
        nav.move(-0.47, reduceMotion: false)
        nav.move(0.02, reduceMotion: false)
        XCTAssertEqual(nav.neighbor, .hyrox)
        XCTAssertEqual(nav.drag.fraction, 0)
        nav.move(0.52, reduceMotion: false)
        XCTAssertEqual(nav.neighbor, .grocery)
        XCTAssertEqual(nav.drag.fraction, 0.52)
        nav.finish(commit: true, reduceMotion: false)
        for next in [MainSection.workouts, .grocery, .workouts, .grocery] {
            try await pause(0.03)
            let sign: CGFloat = next == .workouts ? -1 : 1
            XCTAssertTrue(nav.begin(next, sign: sign))
            nav.move(sign * 0.63, reduceMotion: false)
            nav.finish(commit: true, reduceMotion: false)
        }
        try await pause(0.5)
        XCTAssertTrue(particles(in: window).contains(where: { $0 === ribbon }))
        XCTAssertEqual(nav.selection, .grocery)
        XCTAssertNil(nav.neighbor)
        XCTAssertFalse(nav.settling)
        XCTAssertFalse(SectionSwipe.commits(distance: 143, predicted: 17, width: 393))
        XCTAssertTrue(SectionSwipe.commits(distance: 143, predicted: 134, width: 393))
        nav.select(.dashboard, reduceMotion: true)
        XCTAssertTrue(nav.begin(.grocery, sign: -1))
        nav.move(0.66, reduceMotion: true)
        XCTAssertEqual(nav.drag.fraction, 0)
        nav.finish(commit: false, reduceMotion: true)
        XCTAssertEqual(nav.selection, .dashboard)
    }

    func testReflectionsStayFaintAndMoveIndependently() {
        let steps = (0..<3).map { i in
            let start = GlassReflection.sample(i, time: 0)
            let end = GlassReflection.sample(i, time: 2)
            XCTAssertEqual(start.position, GlassReflection.sample(i, time: 0).position)
            for t in 0..<160 {
                let light = GlassReflection.sample(i, time: Double(t) / 10)
                XCTAssertTrue((0.04...0.15).contains(light.opacity))
                XCTAssertTrue((0.25...0.75).contains(light.position))
            }
            return end.position - start.position
        }
        XCTAssertTrue(steps.contains { $0 > 0 })
        XCTAssertTrue(steps.contains { $0 < 0 })
    }

    func testMenuReflectionHonorsAccessibilityAndQuiet() async throws {
        for (reduce, quiet, opaque, active) in [(false, false, false, true), (true, false, false, true),
                                                (false, true, false, true), (false, false, true, true),
                                                (false, false, false, false)] {
            UserDefaults.standard.set(quiet, forKey: stillKey)
            let window = try show(ZStack {
                Color.black.ignoresSafeArea()
                NagisenActionSheet(title: "Segment", actions: [
                    NagisenAction(title: "Run", selected: true) {},
                    NagisenAction(title: "Walk") {}
                ]) { _ in }.background(Theme.surface)
            }.environment(\._accessibilityReduceMotion, reduce)
             .environment(\.colorScheme, .dark)
             .environment(\.scenePhase, active ? .active : .background)
             .environment(\._accessibilityReduceTransparency, opaque))
            try await pause(0.35)
            let first = try picture(of: window)
            try await pause(0.85)
            let second = try picture(of: window)
            if reduce || quiet || opaque || !active { XCTAssertEqual(change(first, second), 0) }
            else { XCTAssertGreaterThan(change(first, second), 0) }
        }
    }

    func testSectionOrderAndHorizontalIntent() {
        XCTAssertEqual(MainSection.bottomSections, [.dashboard, .grocery, .workouts, .hyrox, .feed])
        let left = CGSize(width: -112, height: 5)
        XCTAssertEqual(SectionSwipe.destination(from: .workouts, movement: left, rtl: false), .hyrox)
        XCTAssertEqual(SectionSwipe.destination(from: .feed, movement: left, rtl: true), .hyrox)
        XCTAssertNil(SectionSwipe.destination(from: .feed, movement: left, rtl: false))
        XCTAssertNil(SectionSwipe.destination(from: .dashboard, movement: left, rtl: true))
        for movement in [CGSize(width: 15, height: 1), CGSize(width: 91, height: 102), CGSize(width: -32, height: 240)] {
            XCTAssertNil(SectionSwipe.destination(from: .workouts, movement: movement, rtl: false))
        }
        XCTAssertFalse(SectionSwipe.commits(distance: 30, predicted: 300, width: 393))
        XCTAssertTrue(SectionSwipe.commits(distance: 123, predicted: 140, width: 393))
        XCTAssertTrue(SectionSwipe.commits(distance: 60, predicted: 216, width: 393))
    }

    private struct TestPager: View {
        @ObservedObject var navigation: SectionNavigation
        var body: some View {
            ZStack {
                NagisenBackdrop()
                SectionPager(selection: navigation.selection, drag: navigation.drag) { page in
                    NavigationStack {
                        ScrollView { Text(page.name) }.sectionSurface()
                    }
                }.environmentObject(navigation)
            }
        }
    }

    func testOneFilamentAcrossCancelledSwipesAndEverySection() async throws {
        let navigation = SectionNavigation()
        field.travel(to: 0, animated: false)
        let window = try show(TestPager(navigation: navigation))
        try await pause(0.4)
        let filament = try XCTUnwrap(particles(in: window).first)
        var time = filament.drawn
        navigation.begin(.grocery, sign: -1)
        navigation.move(-0.19, reduceMotion: false)
        navigation.finish(commit: false, reduceMotion: false)
        try await pause(0.4)
        XCTAssertEqual(navigation.selection, .dashboard)
        XCTAssertNil(navigation.neighbor)
        for next in MainSection.allCases.dropFirst() {
            navigation.begin(next, sign: -1)
            navigation.move(-0.55, reduceMotion: false)
            try await pause(0.15)
            XCTAssertEqual(particles(in: window).count, 1)
            XCTAssertTrue(particles(in: window).first === filament)
            navigation.finish(commit: true, reduceMotion: false)
            try await pause(0.45)
            XCTAssertEqual(navigation.selection, next)
            XCTAssertTrue(particles(in: window).first === filament)
            XCTAssertGreaterThan(filament.drawn, time)
            time = filament.drawn
        }
        XCTAssertGreaterThan(field.section, 3.6)
    }

    /// The finger may already be back while the last page glides in.
    func testTheNextSwipeNeedNotWait() async throws {
        let navigation = SectionNavigation()
        _ = try show(TestPager(navigation: navigation))
        try await pause(0.3)
        for next in [MainSection.grocery, .workouts, .hyrox, .feed] {
            XCTAssertTrue(navigation.begin(next, sign: -1), "a swipe to \(next) starts at once")
            navigation.move(-0.4, reduceMotion: false)
            navigation.finish(commit: true, reduceMotion: false)
            XCTAssertEqual(navigation.selection, next, "the page is the selected one as soon as the finger lifts")
            try await pause(0.03)
        }
        XCTAssertTrue(navigation.settling)
        try await pause(0.5)
        XCTAssertFalse(navigation.settling)
        XCTAssertNil(navigation.neighbor)
        XCTAssertEqual(navigation.drag.fraction, 0)
        navigation.keyboardVisible = true
        XCTAssertFalse(navigation.begin(.hyrox, sign: 1), "typing never turns the page")
    }

    private final class Push: ObservableObject { @Published var on = false }

    private struct Pushing: View {
        @ObservedObject var push: Push
        @ObservedObject var navigation: SectionNavigation
        var body: some View {
            ZStack {
                NagisenBackdrop(under: true)
                NavigationStack {
                    ScrollView { Text("Section") }.sectionSurface()
                        .navigationDestination(isPresented: $push.on) { ScrollView { Text("Page").frame(maxWidth: .infinity) }.background(NagisenBackdrop()) }
                }
            }.environmentObject(navigation)
        }
    }

    func testTheSharedRibbonRestsUnderAPushedPage() async throws {
        let push = Push(), window = try show(Pushing(push: push, navigation: SectionNavigation()))
        try await pause(0.5)
        let shared = try XCTUnwrap(particles(in: window).first { $0.under })
        XCTAssertEqual(shared.drawn, field.time, accuracy: 0.2)
        push.on = true
        try await pause(1.2)
        let page = try XCTUnwrap(particles(in: window).first { !$0.under }), rested = shared.drawn, shown = page.drawn
        try await pause(0.4)
        XCTAssertEqual(shared.drawn, rested, "nobody sees it, so it isn't drawn")
        XCTAssertGreaterThan(page.drawn, shown + 0.2, "the page's own ribbon goes on")
        push.on = false
        try await pause(1.2)
        XCTAssertGreaterThan(shared.drawn, rested + 0.5, "and it is alive again at once")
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
            let ink = CIColor(color: UIColor(Theme.ink).resolvedColor(with: traits))
            let text = luminance(Int(muted.red * 255 + 0.5), Int(muted.green * 255 + 0.5), Int(muted.blue * 255 + 0.5))
            var worst = 21.0
            // Every stretch of the ribbon that lies behind a section, and the coach's after them.
            for (time, section) in [(4.0, 0.0), (11, 1), (18, 2), (47, 3), (25, 4), (33, 5)] {
                let commands = try XCTUnwrap(renderer.queue.makeCommandBuffer())
                renderer.draw(.filament, at: time, section: section, points: 2, dark: dark, to: target, with: commands)
                commands.commit()
                commands.waitUntilCompleted()
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                target.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                for y in stride(from: 0, to: height - 7, by: 8) {
                    for x in stride(from: 0, to: width - 7, by: 8) {
                        var sums = [0.0, 0.0, 0.0]
                        for row in y..<y + 8 {
                            for i in stride(from: (row * width + x) * 4, to: (row * width + x + 8) * 4, by: 4) {
                                let keep = 255 - Int(pixels[i + 3])
                                func over(_ channel: Int, _ page: Int) -> Int { min(255, Int(pixels[i + channel]) + (page * keep + 127) / 255) }
                                // On the bare page, on a clear card, and on a tile inside a card.
                                for cards in 0...2 {
                                    let clear = pow(1 - 0.035, Double(cards))
                                    func through(_ value: Int, _ ink: CGFloat) -> Int { Int(Double(value) * clear + Double(ink) * 255 * (1 - clear) + 0.5) }
                                    sums[cards] += luminance(through(over(2, paper[0]), ink.red), through(over(1, paper[1]), ink.green), through(over(0, paper[2]), ink.blue))
                                }
                            }
                        }
                        for page in sums.map({ $0 / 64 }) {
                            worst = min(worst, (max(text, page) + 0.05) / (min(text, page) + 0.05))
                        }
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
