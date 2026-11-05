import SwiftUI

/// Small filled dot; `pulsing` adds an expanding halo (running sessions, working bots).
/// The halo is a pure function of time (`TimelineView`), so it keeps pulsing after list rows scroll away and back.
struct StatusDot: View {
    var color: Color = .accentColor
    var pulsing = false
    var size: CGFloat = 9

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let period: TimeInterval = 1.3

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                if pulsing && !reduceMotion {
                    TimelineView(.animation) { timeline in
                        let progress = timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: Self.period) / Self.period
                        Circle()
                            .stroke(color.opacity(0.6), lineWidth: 2)
                            .scaleEffect(1 + 1.2 * progress)
                            .opacity(0.9 * (1 - progress))
                    }
                }
            }
            .frame(width: size * 2.2, height: size * 2.2)
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack(spacing: 24) {
        StatusDot(pulsing: true)
        StatusDot(color: .blue)
    }
    .padding()
}
