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
}
