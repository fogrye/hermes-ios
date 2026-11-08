import SwiftUI

/// Shared look: system semantic colors plus the Hermes amber accent (the `AccentColor` asset, tuned per appearance).
enum Theme {
    enum Spacing {
        nonisolated static let xxs: CGFloat = 2
        nonisolated static let xs: CGFloat = 4
        nonisolated static let s: CGFloat = 8
        nonisolated static let m: CGFloat = 12
        nonisolated static let l: CGFloat = 16
        nonisolated static let xl: CGFloat = 24
        nonisolated static let xxl: CGFloat = 32
    }

    enum Radius {
        nonisolated static let small: CGFloat = 8
        nonisolated static let medium: CGFloat = 12
        nonisolated static let large: CGFloat = 16
        nonisolated static let bubble: CGFloat = 18
    }

    /// Tinted surface behind the user's own messages.
    static var userBubble: Color { Color.accentColor.opacity(0.16) }
    /// Card surface on grouped backgrounds.
    static var cardBackground: Color { Color(.secondarySystemGroupedBackground) }
    static var warningTint: Color { Color.orange.opacity(0.14) }
    static var errorTint: Color { Color.red.opacity(0.12) }
    /// An agent is doing something (running turn, working bot, running job): blue dots everywhere.
    static var working: Color { .blue }
    /// Hermes waits for the user's input (approval / clarify answer): yellow dots everywhere.
    static var needsInput: Color { .yellow }
    /// Unread chats: a neutral dot, so it never reads as "working" (blue) or "needs input" (yellow).
    static var unread: Color { Color(.systemGray) }
}

extension Color {
    /// `#RRGGBB` / `RRGGBB`; `nil` for anything else.
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// A stable color for `name` (avatars without an explicit color): the hue Desktop derives from the name.
    static func avatarColor(for name: String) -> Color {
        profileColor(for: name)
    }
}

/// Dark label for controls drawn on the amber accent: the default white is only about 2.6:1 on the light-mode amber.
private struct OnAccentLabel: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.foregroundStyle(Color.black.opacity(isEnabled ? 0.88 : 0.3))
    }
}

extension View {
    func onAccentLabel() -> some View {
        modifier(OnAccentLabel())
    }

    /// Section header of the plain content lists (Chats, Bots, Scheduled): one style everywhere.
    func contentListHeader() -> some View {
        font(.subheadline.weight(.semibold))
            // Explicit colour: list headers are already secondary, and `.secondary` on top dims them twice.
            .foregroundStyle(Color(.secondaryLabel))
            .textCase(nil)
    }

    /// The divider under a row of the plain content lists, drawn in the row's background so it sits on the cell's bottom edge:
    /// a hairline in the system separator colour that starts at the text column (after the avatar, or `leadingInset` when the
    /// row's picture is not an avatar) and runs to the trailing margin, and none under the last row of a section (Messages,
    /// Mail). The list's own separators are off. They also draw above the first row of a section without a header and below
    /// the last row of every section, and while scrolling they lose the inset `listRowSeparatorLeading` gives them: rows that
    /// come into view get a full-width line that stays until the row is reused.
    func rowDivider(isLast: Bool, leadingInset: CGFloat? = nil) -> some View {
        modifier(RowDivider(isLast: isLast, leadingInset: leadingInset))
    }
}

private struct RowDivider: ViewModifier {
    let isLast: Bool
    let leadingInset: CGFloat?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1

    /// The list's row margin, set explicitly so the divider's insets are measured from the same edge as the content's.
    private let margin = Theme.Spacing.l

    func body(content: Content) -> some View {
        content
            .listRowSeparator(.hidden)
            .listRowInsets(.horizontal, margin)
            .listRowBackground(
                Color.clear.overlay(alignment: .bottom) {
                    if !isLast {
                        Rectangle()
                            .fill(Self.color)
                            .frame(height: 1)
                            .padding(.leading, margin + dividerInset)
                            .padding(.trailing, margin)
                    }
                }
            )
    }

    private var dividerInset: CGFloat {
        leadingInset ?? (dynamicTypeSize.isAccessibilitySize ? 0 : RowAvatar.separatorInset(scale: avatarScale))
    }

    /// What the list's own separators render as on iOS 27 (read from screenshots: 1 pt, (232, 232, 232) on white and
    /// (42, 42, 44) on black), as one dynamic colour.
    private static let color = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 84 / 255, green: 84 / 255, blue: 88 / 255, alpha: 0.5)
            : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.12)
    })
}
