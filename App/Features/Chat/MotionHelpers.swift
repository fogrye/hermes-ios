import SwiftUI

/// Disclosure content fades in and out; it scales slightly from its top edge unless Reduce Motion is on.
private struct DisclosureTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }
}

extension View {
    func disclosureTransition() -> some View {
        modifier(DisclosureTransition())
    }
}

/// Pulses while `isActive`; static (full opacity) with Reduce Motion.
struct PulsingDot: View {
    var color: Color
    var size: CGFloat = 8
    var isActive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(isActive && !reduceMotion && dimmed ? 0.35 : 1)
            .onAppear {
                guard isActive, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { dimmed = true }
            }
            .accessibilityHidden(true)
    }
}
