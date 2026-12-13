import SwiftUI

/// Shared look: system semantic colors plus the Hermes amber accent (the `AccentColor` asset, tuned per appearance).
nonisolated enum Theme {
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
        nonisolated static let large: CGFloat = 20
        nonisolated static let bubble: CGFloat = 20
    }

    // Graphite & Signal: neutral surfaces, ink for everything tinted, and one amber signal for the primary action only.

    /// The amber signal (the `AccentColor` asset): only the fill of the primary action, always with `onAccentLabel()`.
    static var signal: Color { Color(uiColor: UIColor(named: "AccentColor") ?? .systemOrange) }
    /// Amber as text or an icon (links, the selected tab): darker in light mode so it passes 4.5:1 on the ground.
    static var signalInk: Color { dynamic(light: 0x8A5A00, dark: 0xFFC94D) }
    /// The tint of everything that is not the primary action: toolbar buttons, menus, toggles, chips.
    static var ink: Color { dynamic(light: 0x111113, dark: 0xF2F2F3) }
    /// Secondary text (previews, labels) and tertiary metadata (times, model ids).
    static var ink2: Color { dynamic(light: 0x55555C, dark: 0xA3A3AB) }
    static var ink3: Color { dynamic(light: 0x6E6E75, dark: 0x8B8B93) }
    /// Screen background, cards and controls on it, quiet fills (chips, secondary buttons) and dividers.
    static var ground: Color { dynamic(light: 0xFAFAF9, dark: 0x0B0B0C) }
    static var surface: Color { dynamic(light: 0xFFFFFF, dark: 0x151517) }
    static var fill: Color { dynamic(light: 0xF1F1EF, dark: 0x1C1C1F) }
    static var hairline: Color { dynamic(light: 0xE6E6E3, dark: 0x2A2A2F) }

    /// Neutral surface behind the user's own messages (amber is kept for actions).
    static var userBubble: Color { dynamic(light: 0xEDEDEA, dark: 0x232327) }
    /// Card surface on grouped backgrounds.
    static var cardBackground: Color { Color(.secondarySystemGroupedBackground) }
    static var warningTint: Color { Color.orange.opacity(0.14) }
    static var errorTint: Color { Color.red.opacity(0.12) }
    /// An agent is doing something (running turn, working bot, running job): blue dots everywhere.
    static var working: Color { dynamic(light: 0x2563EB, dark: 0x5B8CFF) }
    /// Hermes waits for the user's input (approval / clarify answer): yellow dots everywhere, lighter than the signal amber.
    static var needsInput: Color { dynamic(light: 0xFFD60A, dark: 0xFFD60A) }
    /// The "waiting for you" words: the yellow of `needsInput` in dark, a legible dark gold on light.
    static var waitingInk: Color { dynamic(light: 0x8A6A00, dark: 0xFFD60A) }
    /// Unread chats: a neutral dot, so it never reads as "working" (blue) or "needs input" (yellow).
    static var unread: Color { Color(.systemGray) }
    /// Destructive actions (swipe Delete): #C4281C.
    static var danger: Color { dynamic(light: 0xC4281C, dark: 0xFF5A4F) }

    // Delegate agents (the group card in the transcript).
    /// The group card's border (the row dividers are `hairline`).
    static var agentCardLine: Color { dynamic(light: 0xE6E6E3, dark: 0x232327) }
    /// The fill of a completed or stopped agent's mark.
    static var agentMarkFill: Color { dynamic(light: 0xF1F1EF, dark: 0x232327) }
    /// The track of a running agent's ring.
    static var agentRingTrack: Color { dynamic(light: 0xDCE6FB, dark: 0x1F2B47) }
    static var agentFailed: Color { dynamic(light: 0xC4281C, dark: 0xF2665A) }
    static var agentFailedFill: Color { dynamic(light: 0xFDF1EF, dark: 0x2E1715) }
    /// The "Stop agent" pill's text and square (the pill's fill is `agentFailedFill`).
    static var agentStopInk: Color { dynamic(light: 0xA61F14, dark: 0xFF8277) }

    /// One colour per appearance, `0xRRGGBB`. Nonisolated: UIKit and SwiftUI's renderer resolve dynamic colours off the
    /// main thread, so the provider closure must not inherit the main actor (it would trap there).
    /// Every light/dark colour in the app goes through these: a `UIColor { traits in … }` written inside main-actor code
    /// inherits the main actor and traps when the renderer resolves it on another thread.
    nonisolated static func dynamic(light: UInt32, dark: UInt32) -> Color {
        dynamic(light: UIColor(rgb: light), dark: UIColor(rgb: dark))
    }

    nonisolated static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: dynamicUI(light: light, dark: dark))
    }

    nonisolated static func dynamicUI(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}

extension UIColor {
    /// `0xRRGGBB`, opaque.
    nonisolated convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1
        )
    }
}

extension Font {
    /// Agent and tool metadata (times, model ids, tool names, paths): SF Mono that follows Dynamic Type.
    static func meta(_ style: Font.TextStyle = .caption) -> Font {
        .system(style, design: .monospaced)
    }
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
                            .fill(Theme.hairline)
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
