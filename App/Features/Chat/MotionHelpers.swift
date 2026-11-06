import SwiftUI

/// Disclosure content fades in and out; it scales slightly from its top edge unless Reduce Motion is on.
private struct DisclosureTransition: ViewModifier {
    var animatesRemoval: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shown: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
        content.transition(.asymmetric(insertion: shown, removal: animatesRemoval ? shown : .identity))
    }
}

extension View {
    /// `animatesRemoval: false` for content that leaves without the rows below moving with it (see `ReasoningRow`): a
    /// fading ghost would sit over the rows that already took its place.
    func disclosureTransition(animatesRemoval: Bool = true) -> some View {
        modifier(DisclosureTransition(animatesRemoval: animatesRemoval))
    }
}

/// Pulses while `isActive`; static (full opacity) with Reduce Motion.
struct PulsingDot: View {
    var color: Color
    var size: CGFloat = 8
    var isActive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isActive && !reduceMotion {
                BreathingDot(color: color, size: size, dimmedOpacity: 0.35, duration: 0.7)
            } else {
                Circle().fill(color).frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
