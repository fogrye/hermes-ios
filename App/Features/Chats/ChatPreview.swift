import Foundation
import HermesChat
import HermesCore
import HermesMarkdown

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
                    return ChatPreview(text: label(for: attachment.kind, name: attachment.name), fromUser: true)
                }
            case .reasoning, .tool, .notice:
                continue
            }
        }
        return nil
    }

    /// What a row says for a message that is only a picture or a file: a glyph and "Photo" / the file's name.
    static func label(for kind: MessageAttachment.Kind, name: String) -> String {
        kind == .image ? "📷 Photo" : "📄 \(name)"
    }

    /// The first `@image:` / `@file:` reference of a stored user message as the server flattens it into one line (its
    /// preview), or of a multi-line text. `@image:` is ours alone, so it counts anywhere after whitespace; `@file:` only
    /// at the start or after a blank gap or newline (the way attachments follow the text), so `see @file:readme` in prose
    /// stays text.
    private static let reference = try? NSRegularExpression(
        pattern: #"(?:^|\n|\s{2,}|(?<=\s)(?=@image:))@(image|file):(?:`([^`\r\n]+)`|"([^"\r\n]+)"|'([^'\r\n]+)'|(\S+))"#
    )

    /// The note Hermes puts before a picture's message for the model (`[The user attached an image: a.png]`, then
    /// `[Examine it with the vision_analyze tool …]`); chat titles the server derives from a first message start with it.
    private static let imageNotes = ["[The user attached an image", "[Examine it with"]

    /// `stored` (a user message, its server preview or a title derived from it) as a row should quote it: the text without
    /// its attachment references, and when nothing else is left, "📷 Photo" or "📄 name". Text without references is
    /// returned as it is.
    static func friendly(_ stored: String) -> String {
        if stored.hasPrefix(imageNotes[0]) {
            var rest = stored[...]
            while imageNotes.contains(where: rest.hasPrefix) {
                guard let close = rest.firstIndex(of: "]") else { rest = ""; break }
                rest = rest[rest.index(after: close)...].drop { $0.isWhitespace }
            }
            return rest.isEmpty ? label(for: .image, name: "") : friendly(String(rest))
        }
        guard stored.contains("@image:") || stored.contains("@file:"), let reference else { return stored }
        let whole = NSRange(stored.startIndex..., in: stored)
        guard let match = reference.firstMatch(in: stored, range: whole) else { return stored }
        let rest = reference.stringByReplacingMatches(in: stored, range: whole, withTemplate: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { return rest }
        let kind: MessageAttachment.Kind = Range(match.range(at: 1), in: stored).map { stored[$0] } == "image" ? .image : .file
        let path = (2...5).lazy.compactMap { Range(match.range(at: $0), in: stored).map { String(stored[$0]) } }.first ?? ""
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return label(for: kind, name: name.isEmpty ? "File" : name)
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
        let joined = namingDirectives(in: lines.joined(separator: " "))
        let inline = (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnly)))
            .map { String($0.characters) } ?? joined
        return String(collapseWhitespace(inline).prefix(characterLimit))
    }

    /// `::preview{file="/tmp/chart.html"}` of a reply as "📎 chart.html", as the notifier plugin words it; a half-written one
    /// (the head cut off a long reply) and one without a file go. Other text is untouched.
    private static func namingDirectives(in text: String) -> String {
        guard text.contains("::"), let segments = TranscriptDirectives.segments(in: text, endsText: true) else { return text }
        var parts: [String] = []
        for segment in segments {
            switch segment {
            case .text(let prose): parts.append(prose)
            case .directive(let directive):
                if let file = directive.previewFile { parts.append("📎 " + FilePaths.name(of: file)) }
            }
        }
        return parts.joined(separator: " ")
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
        let server = ChatPreview.collapseWhitespace(ChatPreview.friendly(serverPreview ?? ""))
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
