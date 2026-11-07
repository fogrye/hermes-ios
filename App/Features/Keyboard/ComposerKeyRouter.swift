import SwiftUI

/// What the Return key does on a hardware keyboard. The on-screen keyboard never reaches this: its Return key inserts a new
/// line as it always did.
nonisolated enum ReturnKeyMode: String, CaseIterable, Identifiable {
    /// Return sends, Shift-Return (or Option-Return) inserts a new line.
    case sends
    /// Return inserts a new line, only ⌘-Return sends.
    case newline

    static let storageKey = "preferences.returnKey"
    static let `default`: ReturnKeyMode = .sends

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sends: "Sends the message"
        case .newline: "Inserts a new line"
        }
    }

    /// The footer under the picker: what the other chord does.
    var detail: String {
        switch self {
        case .sends: "Shift-Return inserts a new line. ⌘-Return always sends."
        case .newline: "⌘-Return sends. Return inserts a new line."
        }
    }
}

/// The keys of a hardware keyboard the composer reacts to.
nonisolated enum ComposerKey: Equatable {
    case `return`, tab, up, down, escape
}

nonisolated enum SuggestionMove: Equatable {
    case up, down
}

/// What a key press in the composer turns into. `.system` leaves the key to the text editor.
nonisolated enum ComposerKeyAction: Equatable {
    case send
    /// Return on a message that cannot be sent (nothing typed): swallowed, so it never adds a blank line.
    case swallow
    case acceptSuggestion(Int)
    case moveHighlight(SuggestionMove)
    case dismissSuggestions
    case recall(String)
    case cancelEdit
    case system
}

/// What the router needs to know about the composer at the moment of the key press.
nonisolated struct ComposerKeyContext {
    var mode: ReturnKeyMode = .default
    /// Something to send: text or attachments.
    var canSend = false
    var draftIsEmpty = true
    var hasAttachments = false
    var isEditing = false
    var suggestionCount = 0
    var highlighted: Int?
    /// The newest message this chat sent (asked only when an Up arrow could recall it).
    var lastSent: () -> String? = { nil }
}

/// Decides what each hardware key does in the composer. A pure function: the view only applies the answer.
nonisolated enum ComposerKeyRouter {
    static func action(for key: ComposerKey, modifiers: EventModifiers, context: ComposerKeyContext) -> ComposerKeyAction {
        switch key {
        case .return: return returnAction(modifiers: modifiers, context: context)
        case .tab:
            guard modifiers.isEmpty, context.suggestionCount > 0 else { return .system }
            return .acceptSuggestion(SuggestionCursor.clamped(context.highlighted ?? 0, count: context.suggestionCount))
        case .up, .down:
            guard modifiers.isEmpty else { return .system }
            let move: SuggestionMove = key == .up ? .up : .down
            if context.suggestionCount > 0 { return .moveHighlight(move) }
            if key == .up, let recalled = SentRecall.text(
                draftIsEmpty: context.draftIsEmpty, hasAttachments: context.hasAttachments,
                isEditing: context.isEditing, lastSent: context.lastSent
            ) {
                return .recall(recalled)
            }
            return .system
        case .escape:
            guard modifiers.isEmpty else { return .system }
            if context.suggestionCount > 0 { return .dismissSuggestions }
            if context.isEditing { return .cancelEdit }
            return .system
        }
    }

    private static func returnAction(modifiers: EventModifiers, context: ComposerKeyContext) -> ComposerKeyAction {
        let command = modifiers.contains(.command)
        if !command, context.suggestionCount > 0, let highlighted = context.highlighted {
            return .acceptSuggestion(SuggestionCursor.clamped(highlighted, count: context.suggestionCount))
        }
        if command { return context.canSend ? .send : .swallow }
        switch context.mode {
        case .sends:
            // Shift, Option and Control keep their system meaning (a new line).
            if !modifiers.isDisjoint(with: [.shift, .option, .control]) { return .system }
            return context.canSend ? .send : .swallow
        case .newline:
            return .system
        }
    }
}

/// Up in an empty composer brings back the message that was sent last, so a typo is one key from a fix.
nonisolated enum SentRecall {
    static func text(draftIsEmpty: Bool, hasAttachments: Bool, isEditing: Bool, lastSent: () -> String?) -> String? {
        guard draftIsEmpty, !hasAttachments, !isEditing, let text = lastSent(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

/// The highlighted row of the suggestion list, moved by the arrow keys (wrapping at both ends).
nonisolated enum SuggestionCursor {
    static func moved(_ move: SuggestionMove, from index: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        switch (move, index) {
        case (.down, nil): return 0
        case (.up, nil): return count - 1
        case let (.down, index?): return (index + 1) % count
        case let (.up, index?): return (index - 1 + count) % count
        }
    }

    static func clamped(_ index: Int, count: Int) -> Int { max(0, min(index, count - 1)) }
}
