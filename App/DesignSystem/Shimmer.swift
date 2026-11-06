import SwiftUI

/// Sweeps a soft highlight across any view while `active` (a "working on it" affordance). Static dimming under Reduce Motion.
/// The sweep is a layer animation on a mask (`ShimmerSweep`), run by the render server: nothing is evaluated per frame.
struct ShimmerModifier: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let period: TimeInterval = 1.4

    func body(content: Content) -> some View {
        if active {
            if reduceMotion {
                content.opacity(0.6)
            } else {
                content.mask { ShimmerSweep(period: Self.period) }
            }
        } else {
            content
        }
    }
}

extension View {
    func shimmering(_ active: Bool = true) -> some View {
        modifier(ShimmerModifier(active: active))
    }
}

/// Text that shimmers while `active`.
struct ShimmerText: View {
    private let text: String
    private let active: Bool

    init(_ text: String, active: Bool = true) {
        self.text = text
        self.active = active
    }

    var body: some View {
        Text(text).shimmering(active)
    }
}

#Preview {
    VStack(spacing: 16) {
        ShimmerText("ruminating...").font(.headline)
        ShimmerText("Thinking", active: false)
    }
    .padding()
}
