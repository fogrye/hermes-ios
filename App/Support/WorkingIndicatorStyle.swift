import Foundation

/// The glyph shown before "Thinking" while Hermes works. The styles and their frames are the Hermes CLI's / TUI's
/// (`/indicator [ascii|emoji|kaomoji|unicode]`, `display.tui_status_indicator`: `ui-tui/src/components/appChrome.tsx`,
/// `ui-tui/src/i18n/en/content.ts`, `agent/display.py`), plus "Off" for a line of text alone. The choice is this device's:
/// it does not write the server's `display.tui_status_indicator`.
nonisolated enum WorkingIndicatorStyle: String, CaseIterable, Identifiable, Sendable {
    /// Rotating kaomoji faces (the CLI's default).
    case kaomoji
    /// A few emoji that rotate.
    case emoji
    /// The braille spinner (the CLI's `unicode` style).
    case unicode
    /// `| / - \`.
    case ascii
    /// No glyph.
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kaomoji: "Kaomoji"
        case .emoji: "Emoji"
        case .unicode: "Spinner"
        case .ascii: "ASCII"
        case .off: "Off"
        }
    }

    /// What the choice looks like in words, under its row.
    var detail: String {
        switch self {
        case .kaomoji: "Faces such as (◔_◔) and (⌐■_■), changing every few seconds."
        case .emoji: "🪽 🌀 🤔 ✨ 🍵 🔮, one after another."
        case .unicode: "The braille spinner ⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏."
        case .ascii: "A plain | / - \\ spinner."
        case .off: "Just the word and the timer."
        }
    }

    /// The frames, in order (the TUI's own tables). Every frame is drawn into the slot that holds the widest one.
    var frames: [String] {
        switch self {
        case .kaomoji:
            ["(｡•́︿•̀｡)", "(◔_◔)", "(¬‿¬)", "( •_•)>⌐■-■", "(⌐■_■)", "(´･_･`)", "◉_◉", "(°ロ°)", "( ˘⌣˘)♡", "ヽ(>∀<☆)☆",
             "٩(๑❛ᴗ❛๑)۶", "(⊙_⊙)", "(¬_¬)", "( ͡° ͜ʖ ͡°)", "ಠ_ಠ"]
        // The TUI's first frame is ☤ (U+2624), which has no emoji form and draws as a small text glyph beside the colour
        // emoji (and ⚕️ is drawn as text on the iOS simulator too); 🪽 (Hermes's wings) is a real emoji, so every frame renders alike.
        case .emoji: ["🪽", "🌀", "🤔", "✨", "🍵", "🔮"]
        case .unicode: ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
        case .ascii: ["|", "/", "-", "\\"]
        case .off: []
        }
    }

    /// Seconds a frame stays (the TUI's cadence: faces 2.5 s, emoji 0.6 s, the spinners 0.1 s).
    var interval: TimeInterval {
        switch self {
        case .kaomoji: 2.5
        case .emoji: 0.6
        case .unicode, .ascii: 0.1
        case .off: 1
        }
    }

    /// The frame to draw at `date`: the same everywhere on screen at the same moment, with no state to keep.
    func frame(at date: Date) -> String {
        guard !frames.isEmpty else { return "" }
        let tick = Int((date.timeIntervalSinceReferenceDate / interval).rounded(.down))
        return frames[((tick % frames.count) + frames.count) % frames.count]
    }
}
