import Foundation
import HermesCore

/// Parses stored user message content (backend contract §6): the user's text, then `@file:` / `@image:` references,
/// then an optional `--- Attached Context ---` block (inlined file contents) that is never displayed.
public enum UserContentParser {
    static let contextMarker = "--- Attached Context ---"
    private static let filePrefix = "@file:"
    private static let imagePrefix = "@image:"

    public static func parse(_ content: String) -> (text: String, attachments: [MessageAttachment]) {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        var head = normalized
        var tail = ""
        if let range = normalized.range(of: contextMarker) {
            head = String(normalized[..<range.lowerBound])
            tail = String(normalized[range.upperBound...])
        }

        var attachments: [MessageAttachment] = []
        var seen = Set<String>()
        func add(_ kind: MessageAttachment.Kind, path: String) {
            let path = path.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty, seen.insert(path).inserted else { return }
            attachments.append(MessageAttachment(kind: kind, path: path, name: basename(of: path)))
        }

        // Head: reference-only lines are removed from the text; everything else stays.
        var kept: [Substring] = []
        for line in head.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(filePrefix) {
                add(.file, path: String(trimmed.dropFirst(filePrefix.count)))
            } else if trimmed.hasPrefix(imagePrefix) {
                add(.image, path: String(trimmed.dropFirst(imagePrefix.count)))
            } else {
                kept.append(line)
            }
        }

        // Tail: `📄 @file:… (N tokens)` headers and trailing `@image:` lines. Inlined file contents sit inside code
        // fences and are attacker/user data: nothing inside a fence may create an attachment.
        var inFence = false
        for line in tail.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if trimmed.hasPrefix(imagePrefix) {
                add(.image, path: String(trimmed.dropFirst(imagePrefix.count)))
            } else if let range = trimmed.range(of: filePrefix), trimmed.hasPrefix("📄") {
                add(.file, path: stripTokenSuffix(String(trimmed[range.upperBound...])))
            }
        }

        let text = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, attachments)
    }

    private static func basename(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// "/path/note.txt (8 tokens)" → "/path/note.txt"
    private static func stripTokenSuffix(_ text: String) -> String {
        guard let open = text.range(of: " (", options: .backwards), text.hasSuffix(" tokens)") else { return text }
        return String(text[..<open.lowerBound])
    }
}
