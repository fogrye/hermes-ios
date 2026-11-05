import SwiftUI

/// Sweeps a soft highlight across any view while `active` (a "working on it" affordance). Static dimming under Reduce Motion.
/// Driven by a `TimelineView`, so it restarts cleanly whenever `active` flips or the view re-enters the screen.
struct ShimmerModifier: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let period: TimeInterval = 1.4

    func body(content: Content) -> some View {
        if active {
            if reduceMotion {
                content.opacity(0.6)
            } else {
                TimelineView(.animation) { timeline in
                    let elapsed = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
                    // The highlight's centre travels from just left of the view to just right of it, so something is always lit.
                    let center = -0.3 + 1.6 * elapsed / Self.period
                    content.mask {
                        LinearGradient(
                            colors: [.black.opacity(0.5), .black, .black.opacity(0.5)],
                            startPoint: UnitPoint(x: center - 0.5, y: 0.5),
                            endPoint: UnitPoint(x: center + 0.5, y: 0.5)
                        )
                    }
                }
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
