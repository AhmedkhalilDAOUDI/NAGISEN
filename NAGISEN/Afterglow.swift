import SwiftUI

/// Particle plates rendered from the approved tour's seeded weave. The live
/// highlight runs only while visible and leaves the data layer stationary.
struct Afterglow: View {
    enum Form: String, CaseIterable { case ring, ribbon, sea, coffee, bloom, peaks, coach, think, answer, surge, sun, filament }
    let form: Form
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("nagisen.stillArtwork") private var stillArtwork = false
    private var still: Bool { reduceMotion || stillArtwork }
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme

    init(_ form: Form) { self.form = form }

    static func phase(at date: Date, reduceMotion: Bool) -> Double {
        reduceMotion ? 0 : date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) * .pi / 6
    }

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let width = form == .ring ? w * 1.32 : w
            let size = artHeight(width: width, available: h)
            TimelineView(.animation(minimumInterval: 1/15, paused: still || phase != .active)) { tick in
                let t = Self.phase(at: tick.date, reduceMotion: still)
                Image("Glow" + form.rawValue.capitalized)
                    .resizable()
                    .frame(width: width, height: size)
                    .background(Color.black)
                    .overlay {
                        AngularGradient(colors: [.clear, .white.opacity(0.36), .clear, .clear, .white.opacity(0.2), .clear],
                                        center: .center, angle: .radians(t))
                            .blendMode(.overlay)
                            .opacity(0.42)
                    }
                    .compositingGroup()
                    .contrast(form == .surge ? 1.28 : 1)
                    .modifier(GlowInk(light: scheme == .light))
                    .scaleEffect(form == .surge ? 1 : 1 + 0.016 * sin(2*t))
                    .rotationEffect(.degrees([.ring,.coach,.coffee,.answer,.bloom,.think].contains(form) ? 5 * sin(t) : 0))
                    .position(x: w/2, y: h/2 - size * verticalOffset)
            }
        }
        .clipped()
        .blendMode(scheme == .dark ? .screen : .multiply)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func artHeight(width: CGFloat, available: CGFloat) -> CGFloat {
        switch form {
        case .surge: min(width * 644 / 780, available * 1.24)
        case .peaks: min(width * 0.60, available * 1.28)
        case .sea: min(width * 0.68, available * 1.85)
        default: width
        }
    }

    private var verticalOffset: CGFloat {
        switch form {
        case .surge: 0
        case .peaks: 0.14
        case .sea: 0.24
        default: 0
        }
    }
}

private struct GlowInk: ViewModifier {
    let light: Bool
    func body(content: Content) -> some View {
        if light { content.colorInvert().hueRotation(.degrees(180)) }
        else { content }
    }
}

struct GlowButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? .white : Theme.ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 49)
            .background(primary ? Theme.accent : Theme.surface, in: Capsule())
            .overlay(Capsule().stroke(Theme.ink.opacity(0.12), lineWidth: 0.6))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .contentShape(Capsule())
    }
}

struct GlowRow: View {
    let title: String
    var detail = ""
    var icon: String?
    var body: some View {
        HStack(spacing: 11) {
            if let icon { Image(systemName: icon).foregroundStyle(Theme.accentText).frame(width: 21) }
            Text(ui: title).multilineTextAlignment(.leading)
            Spacer(minLength: 3)
            if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.trailing) }
            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(Theme.muted)
        }
        .foregroundStyle(Theme.ink).font(.subheadline)
        .padding(.vertical, 7).frame(minHeight: 52)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
        .contentShape(Rectangle())
    }
}

struct WeeklyLandscape: View {
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(red: 1, green: 0.83, blue: 0.57), Theme.red],
                                         startPoint: .top, endPoint: .bottom))
                .frame(width: 82).shadow(color: Theme.red.opacity(0.45), radius: 28)
                .offset(x: 68, y: -24)
            Afterglow(.peaks)
        }.frame(height: 164).accessibilityHidden(true)
    }
}
