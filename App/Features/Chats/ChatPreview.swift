import Foundation
import HermesChat

/// The last thing said in a chat, as a chat row shows it: plain one-line text and who said it.
nonisolated struct ChatPreview: Equatable, Sendable {
    var text: String
    /// The user's own message ("You: …").
    var fromUser: Bool
}

nonisolated extension ChatPreview {
    /// Longest text kept per chat; rows truncate by line count, so this only bounds memory.
    static let characterLimit = 240

    /// The newest message of a cached transcript that a row can quote: the last assistant reply or the user's last message
    /// (a photo or file alone reads as "Photo" / the file name). Tool calls, reasoning and notices are skipped; an
    /// assistant row that only carries tool calls has no text and is skipped too. `nil` for a chat without either.
    static func lastMessage(in items: [TranscriptItem]) -> ChatPreview? {
        for item in items.reversed() {
            switch item {
            case let .assistant(message):
                let text = plainText(fromMarkdown: message.text)
                if !text.isEmpty { return ChatPreview(text: text, fromUser: false) }
            case let .user(message):
                let text = plainText(fromMarkdown: message.text)
                if !text.isEmpty { return ChatPreview(text: text, fromUser: true) }
                if let attachment = message.attachments.first {
                    return ChatPreview(text: attachment.kind == .image ? "Photo" : attachment.name, fromUser: true)
                }
            case .reasoning, .tool, .notice:
                continue
            }
        }
        return nil
    }

    /// Markdown reduced to the one line a row quotes: fences, heading / list / quote markers and table pipes dropped,
    /// emphasis, code spans and links reduced to their text, whitespace collapsed, at most `characterLimit` characters.
    static func plainText(fromMarkdown markdown: String) -> String {
        var lines: [String] = []
        // Only the head of a long reply matters.
        for raw in markdown.prefix(characterLimit * 3).split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { continue }
            if line.allSatisfy({ "|-: ".contains($0) }) { continue }
            while let first = line.first, first == "#" || first == ">" { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ "] where line.hasPrefix(marker) {
                line.removeFirst(marker.count)
                break
            }
            line = stripOrderedMarker(line).replacingOccurrences(of: "|", with: " ")
            if !line.isEmpty { lines.append(line) }
        }
        let joined = lines.joined(separator: " ")
        let inline = (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnly)))
            .map { String($0.characters) } ?? joined
        return String(collapseWhitespace(inline).prefix(characterLimit))
    }

    private static func stripOrderedMarker(_ line: String) -> String {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return line }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return line }
        return String(rest.dropFirst(2))
    }

    static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// What a chat row says under its title.
nonisolated struct RowPreview: Equatable, Sendable {
    var text: String
    /// Shown with a "You: " prefix.
    var fromUser: Bool
}

nonisolated extension RowPreview {
    /// The preview line of a chat: the last message when the transcript is cached, else the server's preview (the first
    /// user message), and in either case only text that adds something to the title. Titles are often derived from the
    /// first message, so a preview equal to the title, or the start of it, is dropped; one that continues the title keeps
    /// only its continuation ("…in CI where the retry loops"). `nil` when nothing is left: the row has no preview line.
    static func resolve(title: String?, serverPreview: String?, last: ChatPreview?) -> RowPreview? {
        if let last, let text = distinct(last.text, from: title, keepsContinuation: last.fromUser) {
            return RowPreview(text: text, fromUser: last.fromUser)
        }
        let server = ChatPreview.collapseWhitespace(serverPreview ?? "")
        if let text = distinct(server, from: title, keepsContinuation: true) {
            return RowPreview(text: text, fromUser: false)
        }
        return nil
    }

    /// `text` without what the title already says. `nil` when it is the title, or the start of it. When the text goes on
    /// after the title: its continuation behind an ellipsis if `keepsContinuation`, else the whole text.
    static func distinct(_ text: String, from title: String?, keepsContinuation: Bool) -> String? {
        let text = ChatPreview.collapseWhitespace(text)
        guard !text.isEmpty else { return nil }
        let title = comparable(title ?? "")
        guard !title.isEmpty else { return text }
        let words = comparable(text)
        if words.isEmpty || title == words || title.hasPrefix(words + " ") { return nil }
        guard words.hasPrefix(title + " ") else { return text }
        guard keepsContinuation, let rest = continuation(of: text, after: title) else { return text }
        return rest.isEmpty ? nil : "…" + rest
    }

    /// Lowercase letters and digits of `text`, words separated by single spaces (accents and punctuation ignored, so an
    /// ellipsis or a trailing full stop never makes two texts differ).
    static func comparable(_ text: String) -> String {
        var result = ""
        var pendingSpace = false
        for character in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) {
            if character.isLetter || character.isNumber {
                if pendingSpace, !result.isEmpty { result.append(" ") }
                pendingSpace = false
                result.append(character)
            } else {
                pendingSpace = true
            }
        }
        return result
    }

    /// What follows the part of `text` that spells `title` (already `comparable`), without the punctuation between them.
    private static func continuation(of text: String, after title: String) -> String? {
        var matched = 0
        let wanted = Array(title)
        var index = text.startIndex
        while index < text.endIndex, matched < wanted.count {
            let piece = comparable(String(text[index]))
            if piece.isEmpty {
                // A separator matches the space between two words, or nothing.
                if wanted[matched] == " " { matched += 1 }
            } else {
                for character in piece {
                    guard matched < wanted.count, wanted[matched] == character else { return nil }
                    matched += 1
                }
            }
            index = text.index(after: index)
        }
        guard matched == wanted.count else { return nil }
        let rest = text[index...].drop { !($0.isLetter || $0.isNumber) }
        return String(rest)
    }
}
