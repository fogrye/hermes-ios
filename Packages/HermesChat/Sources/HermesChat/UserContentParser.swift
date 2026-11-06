import Foundation
import HermesCore

/// Parses stored user message content (backend contract §6): the user's text, then `@file:` / `@image:` references,
/// then an optional `--- Attached Context ---` block (inlined file contents) that is never displayed.
public enum UserContentParser {
    static let contextMarker = "--- Attached Context ---"
    private static let filePrefix = "@file:"
    private static let imagePrefix = "@image:"

    public static func parse(_ content: String) -> (text: String, attachments: [MessageAttachment]) {
        // A skill invocation is stored as the skill's whole body: the bubble shows what the user typed.
        if let invocation = SkillInvocation.text(from: content) { return (invocation, []) }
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

        let text = MentionNote.strip(kept.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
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

/// The identification note the phone appends to a prompt that `@mentions` agents (Hermes Desktop's Bot Mode wording). The
/// server stores it with the message, so a stored message is shown without it.
public enum MentionNote {
    /// Where the note starts (it follows the user's text after a blank line).
    public static let prefix = "\n\n[@mentions resolved from the Bot Mode roster"
    /// The last words of the note.
    public static let suffix = "say so.]"

    /// `text` without the note; unchanged when it carries none.
    public static func strip(_ text: String) -> String {
        guard let start = text.range(of: prefix), let end = text[start.lowerBound...].range(of: suffix) else { return text }
        return String(text[..<start.lowerBound]) + String(text[end.upperBound...])
    }
}

/// A `/skill` expands into a model-facing message that embeds the skill body (`agent/skill_commands.py`); the chat shows the
/// invocation (`/work fix the leak`). Port of Desktop's `skillInvocationText` (`shared/src/skill-scaffold.ts`).
public enum SkillInvocation {
    private static let prefix = "[IMPORTANT: The user has invoked the "
    private static let singleMarker = "The full skill content is loaded below.]"
    private static let singleInstruction = "The user has provided the following instruction alongside the skill invocation: "
    private static let runtimeNote = "\n\n[Runtime note:"
    private static let bundleMarker = " skill bundle,"
    private static let bundleInstruction = "\nUser instruction: "
    private static let bundleSkillBlock = "\n\n[Loaded as part of the "

    /// The invocation a scaffolded turn came from, or `nil` for ordinary text.
    public static func text(from content: String) -> String? {
        guard content.hasPrefix(prefix) else { return nil }
        let afterPrefix = content.dropFirst(prefix.count)
        guard afterPrefix.first == "\"", let close = afterPrefix.dropFirst().firstIndex(of: "\"") else { return nil }
        let name = afterPrefix[afterPrefix.index(after: afterPrefix.startIndex)..<close].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let label = name.hasPrefix("/") ? name : "/" + name
        let instruction: String
        if content.contains(bundleMarker) {
            instruction = between(content, marker: bundleInstruction, end: bundleSkillBlock, fromEnd: false)
        } else if content.contains(singleMarker) {
            instruction = between(content, marker: singleInstruction, end: runtimeNote, fromEnd: true)
        } else {
            instruction = ""
        }
        guard !instruction.isEmpty else { return label }
        return label + " " + instruction.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func between(_ text: String, marker: String, end: String, fromEnd: Bool) -> String {
        guard let range = text.range(of: marker, options: fromEnd ? .backwards : []) else { return "" }
        let tail = text[range.upperBound...]
        let stop = tail.range(of: end)?.lowerBound ?? tail.endIndex
        return tail[..<stop].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
