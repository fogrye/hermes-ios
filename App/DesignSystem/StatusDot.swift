import SwiftUI

/// Small filled dot; `pulsing` adds an expanding halo. Colors carry meaning app-wide: `Theme.working` (blue) while an
/// agent does something, `Theme.needsInput` (yellow) while it waits for the user.
/// The halo is a repeating linear animation the render server runs on its own, so a pulsing dot costs the main thread
/// nothing per frame (a per-frame `TimelineView` kept the whole view graph updating at the display rate).
struct StatusDot: View {
    var color: Color
    var pulsing = false
    var size: CGFloat = 9

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    private static let period: TimeInterval = 1.3

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                if pulsing && !reduceMotion {
                    Circle()
                        .stroke(color.opacity(0.6), lineWidth: 2)
                        .scaleEffect(expanded ? 2.2 : 1)
                        .opacity(expanded ? 0 : 0.9)
                        .animation(.linear(duration: Self.period).repeatForever(autoreverses: false), value: expanded)
                        .onAppear { expanded = true }
                }
            }
            .frame(width: size * 2.2, height: size * 2.2)
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack(spacing: 24) {
        StatusDot(color: Theme.working, pulsing: true)
        StatusDot(color: Theme.needsInput)
    }
    .padding()
}
