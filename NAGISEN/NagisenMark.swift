import SwiftUI

/// The Orb at rest for the dark Live Activity and Dynamic Island.
/// GlowRing is the same plate used by Afterglow when motion is disabled.
struct NagisenMark: View {
    var body: some View {
        Image("GlowRing")
            .resizable()
            .scaledToFit()
            .scaleEffect(1.32)
            .clipped()
            .blendMode(.screen)
            .accessibilityHidden(true)
    }
}
