import Foundation
import HermesCore

/// A stretch of the draft the composer marks because the app will act on it: a slash command at the start, an `@agent`, an
/// `@file:` reference.
nonisolated struct ComposerHighlight: Equatable {
    enum Kind: Equatable {
        /// A built-in command (`/new`).
        case command
        /// A skill (`/apple-notes`).
        case skill
        /// `@agent`: the message identifies the agent for the model (see `BotMentions`).
        case agent
        /// `@file:path`, `@folder:`, `@git:`, `@url:`, `@diff`, `@staged`: the server expands it into context.
        case reference
    }

    var kind: Kind
    var range: Range<String.Index>
}

/// Finds the highlighted stretches of a draft. Pure: every question that needs the server's catalog or the roster is
/// answered by the caller (`ComposerSuggestionsModel.highlights`).
nonisolated enum ComposerHighlights {
    /// `/command` when the draft opens with one, split the way sending splits it (`SlashCommandLine`): the word runs to
    /// the first whitespace, a bare `/` and a path (`/usr/local`) are prose. The leading `/` is part of the span.
    static func commandSpan(in draft: String) -> Range<String.Index>? {
        guard draft.first == "/" else { return nil }
        let end = draft.firstIndex(where: \.isWhitespace) ?? draft.endIndex
        let word = draft[draft.index(after: draft.startIndex)..<end]
        guard !word.isEmpty, !word.contains("/") else { return nil }
        return draft.startIndex..<end
    }

    /// Context references the server expands (`REFERENCE_PATTERN` of `agent/context_references.py`): `@diff`, `@staged`
    /// and `@file:` / `@folder:` / `@git:` / `@url:` with a value (bare, or quoted and optionally with a `:10-20` range).
    /// A `@file:` still waiting for its value is not a reference yet. Trailing sentence punctuation stays outside, as the
    /// server strips it.
    static func referenceSpans(in draft: String) -> [Range<String.Index>] {
        guard let referencePattern, draft.utf8.contains(UInt8(ascii: "@")) else { return [] }
        return referencePattern.matches(in: draft, range: NSRange(draft.startIndex..., in: draft)).compactMap { match in
            guard let range = Range(match.range, in: draft) else { return nil }
            let end = trimmedEnd(of: draft[range])
            return range.lowerBound < end ? range.lowerBound..<end : nil
        }
    }

    private static let referencePattern = try? NSRegularExpression(
        pattern: #"(?<![\w/])@(?:(?:diff|staged)\b|(?:file|folder|git|url):"#
            + #"(?:`[^`\n]+`|"[^"\n]+"|'[^'\n]+')(?::\d+(?:-\d+)?)?|(?:file|folder|git|url):\S+)"#
    )

    /// `,.;!?` and closers without their opener fall off the end of a bare value (`_strip_trailing_punctuation`).
    private static func trimmedEnd(of token: Substring) -> String.Index {
        var token = token
        while let last = token.last {
            if ",.;!?".contains(last) {
                token = token.dropLast()
            } else if let opener = openers[last], token.filter({ $0 == last }).count > token.filter({ $0 == opener }).count {
                token = token.dropLast()
            } else {
                break
            }
        }
        return token.endIndex
    }

    private static let openers: [Character: Character] = [")": "(", "]": "[", "}": "{"]
}
