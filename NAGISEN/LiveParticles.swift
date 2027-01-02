import Metal
import SwiftUI
import UIKit

/// The approved particle art, alive. Every grain keeps the seed it had on the plate, and its place is
/// worked out on the GPU from that seed and the time alone, so a form never restarts or loses its shape.
/// At time zero a form is the plate it was approved as; the plates stay for still artwork and exports.
final class ParticleRenderer {
    /// A grain of the woven orb: its strand and place on it, then how it strays, weighs and glows.
    struct Grain { var strand, along, spread, drift, mass, size, seed, glow: Float }
    /// One bend of the surface the Surge grains run along.
    struct Fold { var x, y, side, gain, hue, speed: Float }
    typealias Color3 = (Float, Float, Float)

    /// What one frame of one form needs. Plain 4-byte fields, in the shader's order.
    struct Frame {
        var form: Int32 = 0, count: Int32 = 0
        var width: Float = 0, height: Float = 0, density: Float = 1
        var time: Float = 0, wave: Float = 0, clock: Float = 0, radius: Float = 1, light: Float = 1
        var roll: Float = 0, pitch: Float = 0, yaw: Float = 0, headX: Float = 0, headY: Float = 0
        var busy: Float = 0, band: Float = 0, phase: Float = 0, grain: Float = 1, alpha: Float = 1
        var section: Float = 0, points: Float = 1, stream: Float = 0
        var low: Color3 = (0, 0, 0), mid: Color3 = (0, 0, 0), high: Color3 = (0, 0, 0)
        var paper: Color3 = (0, 0, 0), inverted: Float = 0
        var formation: Float = 1, sampleStep: UInt32 = 1
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let grains: MTLRenderPipelineState
    private let ink: MTLRenderPipelineState
    private(set) var weaves: [Int: (buffer: MTLBuffer, count: Int)] = [:]
    let folds: MTLBuffer
    let flow: MTLBuffer
    private var lights: [SIMD2<Int>: MTLTexture] = [:]

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.source, options: nil) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, adds: Bool) -> MTLRenderPipelineState? {
            let plan = MTLRenderPipelineDescriptor()
            plan.vertexFunction = library.makeFunction(name: vertex)
            plan.fragmentFunction = library.makeFunction(name: fragment)
            let target = plan.colorAttachments[0]!
            target.pixelFormat = .bgra8Unorm
            target.isBlendingEnabled = adds
            target.destinationRGBBlendFactor = adds ? .one : .zero
            return try? device.makeRenderPipelineState(descriptor: plan)
        }
        func buffer<T>(_ values: [T]) -> MTLBuffer? {
            device.makeBuffer(bytes: values, length: values.count * MemoryLayout<T>.stride, options: .storageModeShared)
        }
        guard let grains = pipeline("grain", "glow", adds: true), let ink = pipeline("sheet", "ink", adds: false) else { return nil }
        self.device = device
        self.queue = queue
        self.grains = grains
        self.ink = ink
        for size in Set(Afterglow.Form.allCases.map(\.look.weave)) {
            let weave = Self.weave(size)
            weaves[size] = buffer(weave).map { ($0, weave.count) }
        }
        let surge = Self.folds(grains: weaves[Afterglow.Form.surge.look.weave]?.count ?? 0)
        guard weaves.count > 0, let folds = buffer(surge.folds), let flow = buffer(surge.flow) else { return nil }
        self.folds = folds
        self.flow = flow
    }

    /// Adds the grains up on black, then lays that light on the page: over dark paper it glows, on light paper it is ink.
    func draw(_ form: Afterglow.Form, at time: Double, section: Double = 0, points: Double = 1, dark: Bool, formation: Float = 1, miniature: Bool = false,
              to target: MTLTexture, with commands: MTLCommandBuffer) {
        let look = form.look
        guard let weave = weaves[look.weave], let light = lightTexture(target.width, target.height, averaged: form == .filament) else { return }
        var frame = Self.frame(form, at: time)
        frame.count = Int32(weave.count)
        frame.formation = formation
        // Sample the same seeded strands at the wordmark's tiny scale.
        frame.sampleStep = miniature ? 24 : 1
        frame.width = Float(target.width)
        frame.height = Float(target.height)
        frame.density = form == .filament ? 1 : frame.height / frame.width / Float(look.aspect)
        if miniature { frame.density *= 24 }
        frame.section = Float(section)
        frame.points = Float(points)
        frame.paper = dark ? (28 / 255, 27 / 255, 30 / 255) : (249 / 255, 247 / 255, 242 / 255)
        frame.inverted = dark ? 0 : 1

        func pass(_ texture: MTLTexture, _ body: (MTLRenderCommandEncoder) -> Void) {
            let plan = MTLRenderPassDescriptor()
            plan.colorAttachments[0].texture = texture
            plan.colorAttachments[0].loadAction = .clear
            plan.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            plan.colorAttachments[0].storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: plan) else { return }
            encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
            body(encoder)
            encoder.endEncoding()
        }
        pass(light) {
            $0.setRenderPipelineState(grains)
            $0.setVertexBuffer(weave.buffer, offset: 0, index: 0)
            $0.setVertexBuffer(folds, offset: 0, index: 2)
            $0.setVertexBuffer(flow, offset: 0, index: 3)
            $0.drawPrimitives(type: .point, vertexStart: 0, vertexCount: weave.count / Int(frame.sampleStep))
        }
        if light.mipmapLevelCount > 1, let encoder = commands.makeBlitCommandEncoder() {
            encoder.generateMipmaps(for: light)
            encoder.endEncoding()
        }
        pass(target) {
            $0.setRenderPipelineState(ink)
            $0.setFragmentTexture(light, index: 0)
            $0.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    /// Frames are drawn one after another, so everything of the same size shares one light texture.
    private func lightTexture(_ width: Int, _ height: Int, averaged: Bool) -> MTLTexture? {
        if let light = lights[[width, height]] { return light }
        let plan = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: averaged)
        plan.usage = [.renderTarget, .shaderRead]
        plan.storageMode = .private
        let light = device.makeTexture(descriptor: plan)
        lights[[width, height]] = light
        return light
    }
}

// MARK: - The approved look

extension Afterglow.Form {
    struct Look {
        /// The size the orb was woven at, which fixes how many grains it has.
        var weave = 421
        var phase = 0.0
        /// How fast the form lives, against real seconds.
        var tempo = 0.75
        var busy = 0.0
        var grain: Float = 1.38
        var alpha: Float = 0.73
        var palette: [ParticleRenderer.Color3] = Look.rose
        /// Height over width of the plate.
        var aspect = 1.0

        static let rose: [ParticleRenderer.Color3] = [(230, 43, 82), (357, 161, 125), (383, 312, 219)]
        static let teal: [ParticleRenderer.Color3] = [(57, 111, 132), (96, 213, 204), (235, 255, 215)]
        static let honey: [ParticleRenderer.Color3] = [(176, 46, 35), (334, 145, 60), (354, 280, 166)]
        static let lilac: [ParticleRenderer.Color3] = [(114, 56, 115), (246, 131, 157), (367, 290, 224)]
        static let wine: [ParticleRenderer.Color3] = [(327, 59, 97), (327, 136, 129.5), (327, 213, 162)]
        static let violet: [ParticleRenderer.Color3] = [(242, 88, 144), (282, 139, 191.5), (322, 190, 239)]
    }

    var look: Look {
        switch self {
        case .ring: Look(weave: 460, phase: 0.8, tempo: 0.85, grain: 1.34, alpha: 0.68, palette: Look.wine)
        case .coach: Look(weave: 405, phase: 1.4, tempo: 0.85, grain: 1.34, alpha: 0.78, palette: Look.violet)
        case .ribbon: Look(weave: 405, phase: 2.5, tempo: 0.85, grain: 1.34, alpha: 0.68, palette: Look.wine)
        case .sea: Look(alpha: 0.84, palette: Look.teal)
        case .coffee: Look(grain: 1.22, alpha: 0.75, palette: Look.honey)
        case .bloom: Look(phase: 0.6, alpha: 0.86)
        case .peaks: Look(tempo: 0.6, grain: 1.41, alpha: 0.72)
        case .think: Look(phase: 1.2, busy: 1, alpha: 0.83, palette: Look.lilac)
        case .answer: Look(phase: 2.2, alpha: 0.88)
        case .sun: Look(phase: 1.12, tempo: 0.65, palette: Look.honey)
        case .surge: Look(weave: 408, phase: 0.18, tempo: 0.54, aspect: 644.0 / 780)
        case .filament: Look(weave: 250, phase: 0.4, tempo: 0.5, grain: 1.2, alpha: 1.5, palette: Look.wine)
        }
    }
}

extension ParticleRenderer {
    /// The slow body the whole orb shares at a moment: how it breathes, leans and turns.
    static func frame(_ form: Afterglow.Form, at seconds: Double) -> Frame {
        let look = form.look
        // The Surge runs on its own clock over a body that holds still.
        let beat = seconds * look.tempo, body = form == .surge ? 0 : beat
        let pace = 1 + 0.32 * look.busy, time = body * pace
        let breath = 1.24 * body + 0.09 / (1.41 * pace) * (1 - cos(1.41 * time))
        let inhale = 0.038 * sin(breath) + 0.009 * sin(2 * breath + 0.5)
        var frame = Frame()
        frame.form = Int32(Afterglow.Form.allCases.firstIndex(of: form)!)
        // The clock only runs while art is on screen, and a Float stays smooth for days of that.
        frame.time = Float(beat)
        frame.wave = Float(0.38 * time + 1.35 * look.phase)
        frame.clock = Float(645 * time)
        frame.radius = Float(1 + inhale)
        frame.light = Float(1 + 2 * inhale + 0.11 * pow(0.5 + 0.5 * cos(4.8 * body), 5))
        frame.roll = Float(-0.54 + 0.18 * sin(0.29 * time) + 0.25 * look.phase)
        frame.pitch = Float(0.1 * sin(0.63 * time))
        frame.yaw = Float(0.13 * sin(0.52 * time))
        frame.headX = Float(0.016 * sin(0.9 * time))
        frame.headY = Float(0.026 * sin(0.65 * time))
        frame.busy = Float(look.busy)
        frame.stream = Float(0.02 * time)
        frame.band = Float(1.3 * sin(1.15 * time))
        frame.phase = Float(look.phase)
        frame.grain = look.grain
        frame.alpha = look.alpha
        (frame.low, frame.mid, frame.high) = (look.palette[0], look.palette[1], look.palette[2])
        return frame
    }

    /// The tour's own number sequence, so every grain is the one that was approved.
    private struct Sequence {
        var seed: UInt32 = 411
        mutating func next() -> Double {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return Double(seed) / 4_294_967_296
        }
    }

    static func weave(_ size: Int) -> [Grain] {
        var random = Sequence()
        let samples = min(220, max(28, (Double(size) * 0.315 + 19).rounded(.toNearestOrAwayFromZero)))
        let strands = Int((samples * 0.49).rounded(.toNearestOrAwayFromZero))
        var spans: [(strand: Double, start: Double, share: Double, count: Int, glow: Double, fuzz: Double)] = []
        for index in 0..<strands {
            let strand = Double.pi * ((Double(index) + 0.5) / Double(strands) - 0.5)
            let density = (samples * (0.16 + cos(strand))).rounded(.up)
            let count = min(density, 128)
            let glow = 0.49 + pow(random.next(), 3) * 1.05
            let fuzz = random.next() < 0.37 ? 0.069 : 0.009
            var used = 0.0
            for step in 0..<Int(count) {
                let end = (Double(step + 1) * density * 10 / count).rounded(.toNearestOrAwayFromZero)
                spans.append((strand, Double(step) / count, 1 / count, Int(end - used), glow, fuzz))
                used = end
            }
        }
        var grains: [Grain] = []
        grains.reserveCapacity(spans.reduce(0) { $0 + $1.count })
        for span in spans {
            for index in 0..<span.count {
                let stray = random.next() < 0.085
                let offset = (Double(index) + random.next() * 0.9) / Double(span.count)
                let spread = stray ? pow(random.next(), 3) * 0.37 : (random.next() - 0.5) * span.fuzz
                let drift = (stray ? 0.04 : 0.0025) + pow(random.next(), 4) * 0.019
                let mass = 0.58 + random.next() * 0.92
                let size = 0.65 + pow(random.next(), 4) * 0.99
                let seed = 4096 * random.next()
                let glow = span.glow * (0.12 + pow(random.next(), 4) * 1.48)
                _ = random.next() // the tour's birth order; every grain is grown here
                grains.append(Grain(strand: Float(span.strand), along: Float(span.start + offset * span.share), spread: Float(spread),
                                    drift: Float(drift), mass: Float(mass), size: Float(size), seed: Float(seed), glow: Float(glow)))
            }
        }
        return grains
    }

    static let foldSteps = 144, foldStrands = 113

    /// The folded surface behind the Surge, and where each grain rides on it.
    static func folds(grains: Int) -> (folds: [Fold], flow: [SIMD2<Float>]) {
        let packs: [(share: Double, near: [Double], far: [Double], gain: Double, hue: Double)] = [
            (0.55, [-30, 146, 117, 369, 170, 63, 294, 45, 412, 30, 328, 233, 209, 260, 75, 291, 125, 145, 233, 123, 308, 90, 297, 224, -12, 212],
             [-30, 203, 152, 256, 165, 122, 290, 109, 366, 105, 322, 142, 245, 179, 142, 226, 117, 225, 165, 174, 200, 136, 141, 102, -12, 150], 1.0, 0.19),
            (0.82, [-35, 270, 125, 260, 139, 46, 271, 62, 372, 75, 339, 196, 148, 239],
             [-30, 159, 151, 348, 225, 67, 318, 92, 370, 105, 275, 188, 131, 256], 1.06, 0.33),
            (1, [-20, 78, 64, 124, 110, 339, 282, 207, 396, 116, 362, -63, 130, 163],
             [-30, 100, 35, 208, 141, 233, 238, 217, 357, 198, 409, 0, 168, 127], 0.76, 0.43)]
        var random = Sequence()
        let flow = (0..<grains).map { _ -> SIMD2<Float> in
            let kind = random.next()
            let stray = kind < 0.137 ? 7 + 42 * pow(random.next(), 2) : kind < 0.51 ? 1.5 + 3.8 * random.next() : 0.11 + 0.35 * random.next()
            return SIMD2(Float(stray), Float(random.next()))
        }
        func curve(_ edge: [Double], _ at: Int, _ t: Double) -> Double {
            let s = 1 - t
            return edge[at] * s * s * s + 3 * edge[at + 2] * t * s * s + 3 * edge[at + 4] * t * t * s + edge[at + 6] * t * t * t
        }
        var folds: [Fold] = []
        for strand in 0..<foldStrands {
            let pack = packs.first { Double(strand) < $0.share * Double(foldStrands) }!
            let d = random.next(), e = 0.5 - 0.5 * cos(.pi * d), r = random.next(), phase = 2 * .pi * random.next()
            let pieces = Double((pack.near.count - 2) / 6)
            let glint = 0.26 + 1.53 * pow(r, 3) + 0.86 * pow(abs(2 * e - 1), 5)
            let speed = (0.145 + 0.052 * e + 0.025 * sin(phase)) * (4 / pieces)
            for step in 0...foldSteps {
                let f = Double(step) / Double(foldSteps), piece = min(pieces - 1, (f * pieces).rounded(.down))
                let t = f * pieces - piece, at = Int(piece) * 6
                let a = curve(pack.near, at, t), b = curve(pack.near, at + 1, t)
                let c = curve(pack.far, at, t), h = curve(pack.far, at + 1, t)
                let roll = sin(e * .pi), w = e + 0.022 * sin(13 * f + phase) + 0.015 * cos(f * 16 + e * 8)
                let x = a + (c - a) * w + roll * (12 * sin(11 * f + d * 2) + 8 * cos(f * 15)) + 0.7 * cos(phase + 21 * f)
                let y = b + (h - b) * w + roll * (11 * cos(f * 17 + e) + 4 * sin(29 * f)) + 0.7 * sin(phase + 26 * f)
                let gain = glint * pack.gain * min(1, f * 7, (1 - f) * 7) * (0.62 + 0.38 * cos(11 * f + 6 * d))
                let hue = pack.hue + 0.22 * cos(f * 13 + 3 * e) + 0.13 * e + 0.11 * sin(26 * f + phase)
                folds.append(Fold(x: Float(x), y: Float(y), side: Float(2 * e - 1), gain: Float(gain), hue: Float(hue), speed: Float(speed)))
            }
        }
        return (folds, flow)
    }
}

// MARK: - Views

/// The clock every particle keeps, and how far the filament has travelled between sections. Both outlive
/// the screens, so a page that comes or goes never restarts them.
@MainActor final class ParticleField: NSObject, ObservableObject {
    static let shared = ParticleField()

    /// Nil until the shader is compiled, and for good without Metal: the plates show instead.
    @Published private(set) var renderer: ParticleRenderer?
    private(set) var time = 0.0
    /// 0 is the first section, 1 the next; in between, the filament is on its way.
    private(set) var section = 0.0
    private(set) var isTravelling = false
    private(set) var isActive = UIApplication.shared.applicationState != .background
    private var goal = 0.0, speed = 0.0
    private var last = 0.0, livelyUntil = 0.0
    private var link: CADisplayLink?
    private let views = NSHashTable<ParticleView>.weakObjects()

    override private init() {
        super.init()
        for (name, active) in [(UIApplication.didBecomeActiveNotification, true), (UIApplication.willResignActiveNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isActive = active
                    self?.link?.isPaused = !active
                }
            }
        }
        Task.detached(priority: .userInitiated) {
            let renderer = ParticleRenderer()
            await MainActor.run { self.renderer = renderer }
        }
    }

    /// The drag sets only the destination. The existing display link advances
    /// the same grains, without a synchronous Metal render per touch sample.
    func follow(_ position: Double) {
        goal = position
    }

    /// Sends the filament along to another section; it gathers speed and settles like something with weight.
    func travel(to section: Int, animated: Bool = true) {
        goal = Double(section)
        if !animated { (self.section, speed) = (goal, 0) }
        // The sheet under the pages may have rested since the last journey; it catches up before it shows.
        for view in views.allObjects where view.under { view.draw(withPage: true) }
    }

    func add(_ view: ParticleView) {
        views.add(view)
        livelyUntil = CACurrentMediaTime() + 1
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.isPaused = !isActive
        // Common, so nothing freezes under a scrolling finger.
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func remove(_ view: ParticleView) {
        views.remove(view)
        if views.allObjects.isEmpty {
            link?.invalidate()
            link = nil
        }
    }

    /// Whether another page's ribbon lies squarely over this one. A page still sliding or being swiped back does not.
    func covers(_ under: ParticleView) -> Bool {
        views.allObjects.contains { view in
            guard view !== under, view.isRibbon, let window = view.window, window === under.window else { return false }
            let page = (view.layer.presentation() ?? view.layer).convert(view.bounds, to: window.layer.presentation() ?? window.layer)
            return page.insetBy(dx: -1, dy: -1).contains(window.bounds)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        // However long the pause, the art goes on from where it stopped.
        let step = min(max(link.targetTimestamp - last, 0), 0.05)
        last = link.targetTimestamp
        time += step
        speed += (49 * (goal - section) - 14 * speed) * step
        section += speed * step
        isTravelling = abs(goal - section) + abs(speed) > 0.002
        var moving = isTravelling
        var visibleSurge = false
        for view in views.allObjects {
            if view.tick() { moving = true }
            if view.surgeOnScreen { visibleSurge = true }
        }
        if moving { livelyUntil = last + 1 }
        // The faster folds need a steady cadence even after the page settles.
        // Keep the existing idle budget elsewhere and in Low Power Mode.
        let fluid = visibleSurge && !ProcessInfo.processInfo.isLowPowerModeEnabled
        let rate: Float = last < livelyUntil ? 120 : (fluid ? 60 : 30)
        if link.preferredFrameRateRange.preferred != rate {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        }
    }
}

/// Live grains. The layer draws only while it can be seen, and gives its memory back when it leaves the screen.
final class ParticleView: UIView {
    /// The filament keeps to the lower part of the screen, so a frame never redraws all of it.
    static let band: CGFloat = 420

    private let form: Afterglow.Form
    var surgeOnScreen: Bool { form == .surge && isSeen }
    var isRibbon: Bool { form == .filament }
    /// Lies under every section, and rests while a pushed page covers it with a ribbon of its own.
    let under: Bool
    var launchStart: CFTimeInterval?
    var miniature = false

    static func formation(start: CFTimeInterval?, now: CFTimeInterval) -> Float {
        guard let start else { return 1 }
        return Float(min(1, max(0, (now - start - 0.32) / 1.32)))
    }
    private var dark = true, still = false
    private var canvas: CAMetalLayer?
    private weak var page: UIViewController?
    private var origin: CGPoint?
    /// The moment last drawn, on the field's clock.
    private(set) var drawn = -1.0
    private var field: ParticleField { .shared }

    init(_ form: Afterglow.Form, under: Bool = false) {
        self.form = form
        self.under = under
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    func show(dark: Bool, still: Bool) {
        guard dark != self.dark || still != self.still else { return }
        (self.dark, self.still) = (dark, still)
        if window != nil { still ? field.remove(self) : field.add(self) }
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        canvas?.removeFromSuperlayer()
        canvas = nil
        origin = nil
        guard window != nil else { return field.remove(self) }
        let canvas = CAMetalLayer()
        canvas.device = field.renderer?.device
        canvas.pixelFormat = .bgra8Unorm
        canvas.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        canvas.isOpaque = false
        canvas.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
        layer.addSublayer(canvas)
        self.canvas = canvas
        page = sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
        if !still { field.add(self) }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let canvas, bounds.width > 0, bounds.height > 0 else { return }
        if form == .filament {
            canvas.frame = CGRect(x: 0, y: bounds.height - Self.band, width: bounds.width, height: Self.band)
            canvas.drawableSize = CGSize(width: bounds.width * 2, height: Self.band * 2)
            if !still { pin() }
        } else {
            canvas.frame = bounds
            // The plates' own resolution: the same soft grain, at a fixed cost.
            let width: CGFloat = miniature ? 96 : 720
            canvas.drawableSize = CGSize(width: width, height: (width * bounds.height / bounds.width).rounded())
        }
        // The first frame arrives together with the page it belongs to.
        draw(withPage: true)
    }

    /// Returns whether the page this is drawn on is moving.
    func tick() -> Bool {
        if miniature && field.time - drawn < 0.075 { return false }
        let moving = form == .filament && pin()
        if field.time - drawn > 0.015, isSeen, field.isTravelling || !under || !field.covers(self) { draw() }
        return moving
    }

    /// Holds the filament still against the screen while its page slides. A frame reaches the display a little
    /// after the page has moved on, so it leads by as much as the page moved in the last beat and a half.
    @discardableResult private func pin() -> Bool {
        guard let canvas, let window else { return false }
        let band = CGRect(x: 0, y: window.bounds.height - Self.band, width: window.bounds.width, height: Self.band)
        let frame = (layer.presentation() ?? layer).convert(band, from: window.layer.presentation() ?? window.layer)
        let step = CGVector(dx: frame.minX - (origin?.x ?? frame.minX), dy: frame.minY - (origin?.y ?? frame.minY))
        origin = frame.origin
        let target = max(abs(step.dx), abs(step.dy)) < 100 ? frame.offsetBy(dx: step.dx * 1.5, dy: step.dy * 1.5) : frame
        if canvas.frame != target { canvas.frame = target }
        return abs(step.dx) + abs(step.dy) > 0.05
    }

    /// On the screen, and not behind a sheet or cover that hides it.
    private var isSeen: Bool {
        guard let window, let canvas else { return false }
        let root = window.layer.presentation() ?? window.layer
        let seen = (layer.presentation() ?? layer).convert(canvas.frame, to: root).intersection(window.bounds)
        guard !seen.isEmpty else { return false }
        // A full-screen cover without a colour of its own lets the page through, as a celebration does.
        guard let cover = page?.presentedViewController, let sheet = cover.viewIfLoaded, sheet.window === window,
              cover.modalPresentationStyle != .overFullScreen || sheet.backgroundColor != nil else { return true }
        return !(sheet.layer.presentation() ?? sheet.layer).convert(sheet.bounds, to: root).insetBy(dx: -1, dy: -1).contains(seen)
    }

    func draw(withPage: Bool = false) {
        guard field.isActive, let canvas, let renderer = field.renderer else { return }
        canvas.presentsWithTransaction = withPage
        guard let drawable = canvas.nextDrawable(), let commands = renderer.queue.makeCommandBuffer() else { return }
        drawn = field.time
        renderer.draw(form, at: still ? 0 : field.time, section: still ? 0 : field.section, points: 2, dark: dark,
                      formation: Self.formation(start: launchStart, now: CACurrentMediaTime()), miniature: miniature,
                      to: drawable.texture, with: commands)
        if withPage {
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            commands.present(drawable)
            commands.commit()
        }
    }
}

struct LiveParticles: UIViewRepresentable {
    let form: Afterglow.Form
    var under = false
    var still = false
    var launchStart: CFTimeInterval?
    var miniature = false
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> ParticleView { ParticleView(form, under: under) }
    func updateUIView(_ view: ParticleView, context: Context) {
        view.launchStart = launchStart
        view.miniature = miniature
        view.show(dark: scheme == .dark, still: still)
    }
}

/// The one ribbon of particles that runs behind every section, the same from page to page.
struct SectionFilament: View {
    var under = false
    @ObservedObject private var field = ParticleField.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("nagisen.stillArtwork") private var stillArtwork = false

    var body: some View {
        // Whoever asks iOS for more contrast gets bare paper.
        if field.renderer != nil, contrast == .standard {
            LiveParticles(form: .filament, under: under, still: reduceMotion || stillArtwork).accessibilityHidden(true)
        }
    }
}

// MARK: - Shader

extension ParticleRenderer {
    /// Compiled when the app opens: the project then builds without the separate Metal toolchain download.
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    constant float TAU = 6.28318530718;
    enum Form { \(Afterglow.Form.allCases.map(\.rawValue).joined(separator: ", ")) };

    struct Grain { float strand, along, spread, drift, mass, size, seed, glow; };
    struct Fold { float x, y, side, gain, hue, speed; };
    struct Frame {
        int form, count;
        float width, height, density;
        float time, wave, clock, radius, light;
        float roll, pitch, yaw, headX, headY;
        float busy, band, phase, grain, alpha;
        float section, points, stream;
        packed_float3 low, mid, high, paper;
        float inverted;
        float formation; uint sampleStep;
    };
    struct Body { float2 at; float power, tint; };
    /// Where a grain is on the canvas (-1...1 each way), how big in plate pixels, and its light.
    struct Speck { float2 at; float radius; float3 light; };

    // The orb: a sphere of strands that folds, leans and breathes, with each grain swaying by its own weight.
    static Body orb(Grain g, constant Frame &f) {
        // Grains stream along their strands, neighbouring strands at their own pace.
        float u = TAU * (g.along + f.stream * (.7 + .6*fract(7.3*g.strand))), w = cos(g.strand);
        float3 p = float3(w * sin(u), sin(g.strand), w * cos(u));
        float wave = sin(3.7*p.x + 2.8*p.z + f.wave) * cos(3.1*p.y - .6*f.wave) + .44 * sin(6*p.y + 3*p.z - f.wave);
        float ripple = sin(5*p.x - 3*p.y + 2*p.z + wave + .5*f.wave);
        float bend = .34*wave + .14*ripple + f.pitch;
        float v = p.y*cos(bend) + p.z*sin(bend), depth = p.z*cos(bend) - p.y*sin(bend);
        float turn = .22 * sin(4*p.y + f.wave) + f.yaw;
        float h = p.x*cos(turn) - depth*sin(turn);
        float2 at = float2(h*cos(f.roll) - v*sin(f.roll), h*sin(f.roll) + v*cos(f.roll));
        at *= f.radius * (.94 + .045*wave + .022*ripple);
        float tick = (g.seed + f.clock*g.mass) / 4096;
        float2 sway = sin(TAU * fract(float2(tick*1.28 + .25, tick)));
        at = at * (1 + g.spread + g.drift*sway.y) + g.drift*sway + float2(f.headX, f.headY);
        float sweep = f.busy * max(0.0, 1 - abs(at.x + .24*at.y - f.band) * 3.2);
        return { at, f.light * g.glow * (.8 + .4*depth) * (1 + .36*ripple) * (1 + .52*sweep + .13*sway.y),
                 saturate((.52*p.x - .50*p.y + .33*p.z + .38*wave - .08) * 1.6) };
    }

    // One bend of the Surge at a moment: x, y, gain and hue.
    static float4 bent(Fold n, float f, float t) {
        float beat = t*16.2, pulse = beat + n.x*.013 - 3.75 + n.side*.35;
        float wave = sin(pulse), fall = cos(pulse), lift = .72*wave + .24*wave*wave;
        float wind = sin(f*16 - 4*t + n.side*2.3), roll = cos(12*f - 2.1*t + 2*n.side);
        float gleam = pow(.5 + .5*cos(18*f - 7*t + 1.35*n.side), 3.0);
        return float4((n.x - 195 + (n.x - 205)*.048*wave + 3.6*fall + 6*roll + 2.5*n.side*wind) / 200.5,
                      (n.y - 161 - 10*lift + (n.y - 160)*.065*wave + 9*wind + 3.6*n.side*roll + 4*fall*n.side) / 200.5,
                      n.gain * (.82 + .52*gleam + .10*fall), n.hue + .32*gleam);
    }

    static Speck place(uint id, Grain g, constant Frame &f, const device Fold *folds, const device float2 *flow) {
        Body b = orb(g, f);
        float x = b.at.x, y = b.at.y, t = f.time;
        float r = length(b.at), a = atan2(y, x), q = b.tint, e = b.power * f.alpha;
        float2 p = b.at;
        float grain = f.grain * g.size;
        // The orb's own light, shared by the forms that stay closest to it.
        float shade = .75*q + .125*(1 - y);
        switch (f.form) {
        case ring: {
            float rr = min(265.0, 165 + 71*r + 12*sin(3*a + 5*r + f.phase + .35*t) + 7*cos(5*a - 3*r - .25*t));
            p = rr / 360 * float2(cos(a), sin(a));
            e *= .93 * min(1.0, 1.9*r) * saturate((rr - 184) / 33) * saturate((265 - rr) / 14);
            q = shade;
            // Move each grain radially from its living sphere onto its own
            // final orbit. Both endpoints use the same field time and seed.
            if (f.formation < 1) {
                float u = smoothstep(0.0, 1.0, f.formation);
                float angle = a + .11 * sin(TAU * .5 * u) * (1 - saturate(r));
                float radius = mix(.69 * r, rr / 360, u);
                p = radius * float2(cos(angle), sin(angle));
                e = mix(b.power * f.alpha * .89, e, u);
                q = mix(.78 * shade + .22 * b.tint, shade, u);
            }
            break;
        }
        case coach:
            p *= 258.0 / 360;
            q = shade;
            break;
        case ribbon:
            p = float2(319*x, 10 + 88*y + 76*sin(3*x - 1 + .7*sin(.4*t)) + 16*x) / 360;
            q = shade;
            break;
        case peaks: {
            float u = 1.08*x, range = id % 4, level = .149*range, swell = .45*(sin(.3*t + range) - sin(range));
            float v = .14 + level + y*(.23 + .13*level) + .25*cos(3.7*u - 1.2 + 1.08*range + swell) + .071*cos(8*u + range - 2*swell)
                + .047*sin(15*u + .75*range + .35*t) + .019*sin(26*u - 2*range);
            if (range == 0 && u > .1 && u < .6) v += .16;
            p = float2(u, v);
            q = .18 + .54*q + .21*(1 - y);
            e *= (f.alpha + level) / f.alpha;
            break;
        }
        case sun: {
            float u = .718*x, v = .995*y + .267;
            q = .28 + .5*q - .31*y;
            if (v > .22) {
                float depth = v - .22;
                v = .22 + .51*depth;
                u = 1.15*u + .05*sin(211*v + 2*t) + .073*sin(91*y + t);
                v += .008*cos(23*x + 2*t);
                e *= max(0.0, 1 - .92*depth) * (.21 + .78*pow(.5 + .5*sin(152*y + t), 3.0));
                q *= .78;
            }
            p = float2(u, v);
            break;
        }
        case sea: {
            float v = .36 + .29*y + .125*sin(3.51*x + t) + .078*sin(5*x + 2*y - .75*t);
            if (id % 3 == 0) { v = .49 + .35*y + .15*cos(3.3*x + t + .12); e *= .69; }
            p = float2(1.12*x, v);
            q = .32 + .46*q - .43*y;
            break;
        }
        case coffee: {
            float s = a + 3*r + .47*t;
            p = .568*r * float2(cos(s), sin(s));
            q = .13 + .72*q;
            if (id % 3 == 0) { p = .69*(.93 + .05*r) * float2(cos(a), sin(a)); q = .82; e *= .39/.75; }
            break;
        }
        case bloom: {
            float k = .56 + .23*r + .114*cos(8*a + 5*r + sin(3*a) + .54*t) + .04*sin(4*a - t);
            p = .84*k * float2(cos(a), sin(a));
            e *= saturate((k - .49) * 12);
            q = .18 + .29*q + .18*(1 + sin(6*a + 6*r));
            break;
        }
        case think: {
            float s = a + .18*t, k = .58 + .23*r + .1*sin(3*s - 4*r);
            float2 n = float2(.89*k*cos(s), .5429*k*sin(2*s) + .12*y);
            float c = cos(-.47), d = sin(-.47);
            p = float2(c*n.x - d*n.y, d*n.x + c*n.y);
            q = .2 + .46*q + .24*(1 + sin(2*s));
            break;
        }
        case answer: {
            float s = a + 2.75*r + .11*t, k = .135 + .44*r + .097*sin(5*s - 4*r);
            p = k * float2(cos(s), sin(s));
            q = .29 + .56*q + .13*sin(5*a);
            break;
        }
        case surge: {
            float2 own = flow[id];
            uint first = id * \(foldStrands) / uint(f.count) * \(foldSteps + 1);
            float s = fract(own.y + t*folds[first].speed + t*.067 + .006*sin(t*16.2 - .6)) * \(foldSteps);
            uint j = min(uint(s), \(foldSteps - 1)u);
            float4 n = mix(bent(folds[first + j], j / \(foldSteps).0, t), bent(folds[first + j + 1], (j + 1) / \(foldSteps).0, t), s - j);
            p = n.xy + b.at*own.x*.005;
            // The plate was cut from a wider canvas that fades in from the left.
            e = g.size*g.size*b.power * (own.x > 7 ? 3.5 : 5.02) * n.z * saturate((p.x + 1) / .32);
            q = n.w + .116*q;
            p *= float2(802.0 / 780, 802.0 / 644);
            grain = .976 * (802.0/780 * 720/920);
            break;
        }
        case filament: {
            // One endless ribbon. Every section is a stretch of it, and the grains stream along it.
            float side = sin(g.strand), own = fract(sin(g.strand * 91.7) * 437.5), s = f.section;
            float along = fract(g.along + own + t*(.012 + .010*own) - .55*s) * 1.12 - .06, X = along + .55*s;
            float middle = 205 + 60*sin(TAU*.62*X + .23*t + .6 + .5*s) + 28*sin(TAU*1.31*X - .31*t + 2.1 - .8*s)
                + 9*sin(TAU*2.7*X + .5*t + s);
            float width = 13 + 40*pow(.5 + .5*sin(TAU*.83*X - .2*t + 1 + .7*s), 1.5);
            float twist = TAU*.95*X + .37*t + .6*s + 1.1*side;
            float up = middle + side*width*cos(twist) + 7*sin(3*side + TAU*1.3*X + .5*t)
                + 60*g.spread + 170*g.drift*sin(g.seed + .8*t);
            float depth = side*sin(twist);
            p = float2(2*(along + .012*depth) - 1, 1 - 2*up*f.points/f.height);
            e = f.alpha * g.glow * (.6 + .4*depth) * (.8 + .2*sin(g.seed + 1.3*t*g.mass));
            q = .04 + .24*(.5 + .5*side) + .34*(.5 + .5*sin(TAU*.7*X + .3*t));
            break;
        }
        }
        q = saturate(q) * 2;
        float3 color = q < 1 ? mix(float3(f.low), float3(f.mid), q) : mix(float3(f.mid), float3(f.high), q - 1);
        return { p, grain, color * e / 255 };
    }

    struct Dot { float4 position [[position]]; float size [[point_size]]; float2 reach [[flat]]; float3 light [[flat]]; };

    vertex Dot grain(uint id [[vertex_id]], const device Grain *grains [[buffer(0)]], constant Frame &f [[buffer(1)]],
                     const device Fold *folds [[buffer(2)]], const device float2 *flow [[buffer(3)]]) {
        uint index = id * f.sampleStep;
        Speck s = place(index, grains[index], f, folds, flow);
        float2 size = float2(f.width, f.height);
        // The tour measured from pixel corners; Metal samples their middles.
        float2 at = s.at + 1 / size;
        float radius = s.radius * (f.form == filament ? f.points / 2 : f.width / 720), across = max(2.0, 2*radius);
        return { float4(at.x, -at.y, 0, 1), across, float2(across, radius), s.light * f.density };
    }

    // A small grain shares its light between its four nearest pixels, so it glides instead of stepping.
    fragment float4 glow(Dot in [[stage_in]], float2 spot [[point_coord]]) {
        float2 d = (spot - .5) * in.reach.x;
        float r2 = in.reach.y * in.reach.y, fall = max(0.0, 1 - dot(d, d) / r2);
        float share = in.reach.y < 1.65 ? 1.05 * r2 * (1 - abs(d.x)) * (1 - abs(d.y)) : fall * fall;
        return float4(in.light * share, 0);
    }

    vertex float4 sheet(uint id [[vertex_id]]) { return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1); }

    // Written so that laying it over the paper gives a screen in the dark and a multiply in the light.
    fragment float4 ink(float4 at [[position]], texture2d<float> grains [[texture(0)]], constant Frame &f [[buffer(1)]]) {
        float3 light = grains.read(uint2(at.xy)).rgb, paper = f.paper, hue = float3(.213, .715, .072);
        if (f.form == surge) {
            // The plate's wine haze and contrast.
            float2 far = (at.xy / float2(f.width, f.height) - float2(.57, .42)) / .4;
            float3 page = mix(float3(28, 27, 30), float3(117, 38, 60), .188 * max(0.0, 1 - length(far))) / 255;
            light = saturate((page + light*(1 - page)) * 1.28 - .14);
        }
        if (f.form == filament) {
            // Text lies over this one. Each patch the size of a letter is held to a mean that keeps small
            // text at 4.5:1 and icons at 3:1; single grains inside it may still sparkle.
            constexpr sampler smooth(filter::linear, mip_filter::linear);
            float3 near = grains.sample(smooth, at.xy / float2(f.width, f.height), level(3)).rgb;
            float most = max3(near.r, near.g, near.b), limit = .08;
            if (f.inverted != 0) {
                // On light paper it is the ink's darkness that counts, and there is far less to spare.
                most = dot(saturate(2*dot(near, hue) - near), hue);
                limit = .014;
            }
            light *= limit * tanh(min(most / limit, 5.0)) / max(most, 1e-4);
            // There a loose dark grain would pass for dust.
            if (f.inverted != 0) light *= min(1.0, .1 / max(max3(light.r, light.g, light.b), 1e-4));
        }
        // No alpha, so whatever is behind keeps all of its own light.
        if (f.inverted == 0) return float4(light * (1 - paper), 0);
        // Inverted, with its hue turned back half a circle.
        float3 left = 1 - light;
        left = saturate(2*dot(left, hue) - left);
        float least = min3(left.r, left.g, left.b);
        // Ivory has a little red to spare, so the filament can glow there and not only darken.
        float blush = f.form == filament ? min(1 - paper.r, 3*(1 - left.g)) : 0;
        return float4(paper*(left - least) + float3(blush, 0, 0), 1 - least);
    }
    """
}
