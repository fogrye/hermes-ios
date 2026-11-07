import SwiftUI

/// What a list row's avatar badge says: a color and whether it pulses (blue = working, yellow = needs input, …).
struct RowStatus: Equatable {
    var color: Color
    var pulsing = false

    static let working = Self(color: Theme.working, pulsing: true)
    static let needsInput = Self(color: Theme.needsInput)
}

/// The leading avatar of a Chats / Bots / Scheduled row, with its status as a small badge on the lower trailing edge.
/// Chats without a badge belong to Hermes itself and show its avatar. Sized with Dynamic Type, capped at 60 pt so
/// large text never turns the avatar into a banner; the badge sits in an overlay and never changes the row's layout.
struct RowAvatar: View {
    var badge: AgentBadge?
    var status: RowStatus?
    /// Diameter at the default text size.
    var baseSize: CGFloat = Self.defaultSize
    /// Accessibility identifier of the avatar ("" for none).
    var identifier = ""

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    /// The diameter every content row draws its avatar at (Messages-sized: the text column beside it is two lines).
    static let defaultSize: CGFloat = 46

    /// The size the avatar is drawn at; rows align text columns to it.
    static func size(base: CGFloat, scale: CGFloat) -> CGFloat { min(base * scale, 60) }

    /// Where a row's separator starts, at the text column: avatar plus the gap before the text (`scale` is the row's
    /// own `@ScaledMetric(relativeTo: .body)` of 1).
    static func separatorInset(scale: CGFloat) -> CGFloat { size(base: defaultSize, scale: scale) + Theme.Spacing.m }

    private var size: CGFloat { Self.size(base: baseSize, scale: scale) }
    private var dot: CGFloat { max(9, size * 0.22) }

    var body: some View {
        avatar
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if let status {
                    ZStack {
                        Circle().fill(Color(.systemBackground)).frame(width: dot + 5, height: dot + 5)
                        StatusDot(color: status.color, pulsing: status.pulsing, size: dot)
                            .frame(width: dot, height: dot)
                    }
                    .frame(width: dot + 5, height: dot + 5)
                    .offset(x: 2, y: 2)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.snappy, value: status)
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var avatar: some View {
        if let badge {
            AvatarView(badge: badge, size: size)
        } else {
            AvatarView(name: "Hermes", image: nil, color: nil, size: size, seed: "default")
        }
    }
}
