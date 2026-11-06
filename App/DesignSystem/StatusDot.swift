import SwiftUI

/// Small filled dot; `pulsing` adds an expanding halo. Colors carry meaning app-wide: `Theme.working` (blue) while an
/// agent does something, `Theme.needsInput` (yellow) while it waits for the user.
/// The halo is a Core Animation animation on a layer (`HaloView`), so the render server runs it and a pulsing dot costs
/// the app nothing per frame (SwiftUI's `repeatForever` keeps a display link busy in the app: about 2.5 % of a core).
struct StatusDot: View {
    var color: Color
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
                    HaloView(color: color, diameter: size, period: Self.period)
                        .frame(width: size * 2.2, height: size * 2.2)
                        .allowsHitTesting(false)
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
