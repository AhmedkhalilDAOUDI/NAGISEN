import SwiftUI

/// The approved particle forms, alive. Still artwork, exported cards and a phone without Metal get the plates
/// they were approved as, which are the same forms at rest.
struct Afterglow: View {
    enum Form: String, CaseIterable { case ring, ribbon, sea, coffee, bloom, peaks, coach, think, answer, surge, sun, filament }
    let form: Form
    @ObservedObject private var field = ParticleField.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("nagisen.stillArtwork") private var stillArtwork = false
    @Environment(\.exportsStill) private var exportsStill
    @Environment(\.colorScheme) private var scheme
    private var still: Bool { reduceMotion || stillArtwork || exportsStill || field.renderer == nil }

    private let launchStart: CFTimeInterval?
    private let miniature: Bool

    init(_ form: Form, launchStart: CFTimeInterval? = nil, miniature: Bool = false) {
        self.form = form
        self.launchStart = launchStart
        self.miniature = miniature
    }

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let width = form == .ring ? w * 1.32 : w
            let size = artHeight(width: width, available: h)
            Group {
                if still {
                    Image("Glow" + form.rawValue.capitalized)
                        .resizable()
                        .background(Color.black)
                        .compositingGroup()
                        .contrast(form == .surge ? 1.28 : 1)
                        .modifier(GlowInk(light: scheme == .light))
                } else {
                    LiveParticles(form: form, launchStart: launchStart, miniature: miniature)
                }
            }
            .frame(width: width, height: size)
            .position(x: w/2, y: h/2 - size * verticalOffset)
        }
        .clipped()
        // Live grains are already drawn as light on dark paper and ink on light paper.
        .blendMode(!still ? .normal : scheme == .dark ? .screen : .multiply)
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

private struct ExportsStill: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Set while a view is turned into an image, which can only hold a plate.
    var exportsStill: Bool {
        get { self[ExportsStill.self] }
        set { self[ExportsStill.self] = newValue }
    }
}

private struct GlowInk: ViewModifier {
    let light: Bool
    func body(content: Content) -> some View {
        if light { content.colorInvert().hueRotation(.degrees(180)) }
        else { content }
    }
}

/// Keep the dashboard grain size and color treatment in every wordmark.
/// A small layout slot preserves the original baseline and label spacing.
struct LivingOrbMark: View {
    var size: CGFloat = 16
    var slot: CGFloat? = nil

    var body: some View {
        Afterglow(.ring, miniature: size <= 22)
            .frame(width: size, height: size)
            .frame(width: slot ?? size, height: slot ?? size)
    }
}

struct GlowButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("nagisen.stillArtwork") private var still = false
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? .white : Theme.ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 49)
            .background {
                if primary { Capsule().fill(Theme.accent) }
                else { Color.clear.nagisenGlass(in: Capsule()) }
            }
            .overlay(Capsule().stroke(Theme.ink.opacity(0.12), lineWidth: 0.6))
            .overlay(alignment: .top) {
                if primary { GlassReflection(tint: .white, offset: 1.4).padding(.top, 1) }
            }
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion || still ? nil : .easeOut(duration: configuration.isPressed ? 0.07 : 0.16),
                       value: configuration.isPressed)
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
