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

    enum Layout {
        /// The widest a reading column of the chat grows (the rows' own side padding included). Wider screens (an iPhone in
        /// landscape) centre the column instead of stretching a paragraph across the whole width, as Messages and Desktop do.
        nonisolated static let columnWidth: CGFloat = 720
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

/// Dark label for controls drawn on the amber accent: the default white is only about 2.6:1 on the light-mode amber. A
/// disabled control has a dimmed, nearly grey fill, on which the system's tertiary label is about 2:1 in dark mode (measured
/// from a screenshot) and the old dark-on-amber label was about 1.3:1: it takes the primary label at 60 %, over 4:1 on that
/// fill in light and dark.
private struct OnAccentLabel: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled {
            content.foregroundStyle(Color.black.opacity(0.88))
        } else {
            content.foregroundStyle(Color.primary.opacity(0.6))
        }
    }
}

extension View {
    func onAccentLabel() -> some View {
        modifier(OnAccentLabel())
    }

    /// The header of a section of a plain list, which stays at the top while its rows scroll: the system background behind
    /// the text, or a row passing under it shows through (on a phone on its side the pinned header sat on top of a row).
    func pinnedHeader() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.systemBackground))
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
    @Environment(\.displayScale) private var displayScale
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
                            .fill(Color(.separator))
                            .frame(height: 1 / displayScale)
                            .padding(.leading, margin + dividerInset)
                            .padding(.trailing, margin)
                    }
                }
            )
    }

    private var dividerInset: CGFloat {
        leadingInset ?? (dynamicTypeSize.isAccessibilitySize ? 0 : RowAvatar.separatorInset(scale: avatarScale))
    }
}
