import Foundation

/// A Markdown image whose target is a file on the Hermes host: `![alt](/tmp/chart.png)`, `![](~/shots/a.gif)`,
/// `![](<file:///tmp/my%20shot.png>)`. It is how an agent shows a picture it made, so it is drawn like a `MEDIA:` tag (the
/// picture, from the host); a web address or a `data:` target is not a file of the host and stays what the text renderer makes of
/// it. Only the image syntax is read here: a path in prose is not.
public enum MarkdownImages {
    /// What a Markdown image of the host may be a file of.
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "svg"]

    /// Whether `text` could hold an image (cheap pre-check).
    public static func mightContainImages(_ text: String) -> Bool { text.contains("![") }

    /// The parts of `paragraph` when it holds at least one image of a host file (the image is `.media(path)`, the prose around it
    /// stays text), `nil` otherwise.
    public static func parts(in paragraph: String) -> [MediaTagPart]? {
        guard mightContainImages(paragraph) else { return nil }
        var parts: [MediaTagPart] = []
        var text = ""
        var found = false
        var rest = paragraph[...]
        func flush() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(.text(trimmed)) }
            text = ""
        }
        while let open = rest.range(of: "![") {
            text += rest[..<open.lowerBound]
            guard let image = image(at: open.lowerBound, in: rest) else {
                text += "!["
                rest = rest[open.upperBound...]
                continue
            }
            found = true
            flush()
            parts.append(.media(image.path))
            rest = rest[image.end...]
        }
        guard found else { return nil }
        text += rest
        flush()
        return parts
    }

    /// The paths of the host's images in `text`, in order.
    public static func paths(in text: String) -> [String] {
        (parts(in: text) ?? []).compactMap { if case .media(let path) = $0 { path } else { nil } }
    }

    // MARK: Scanner

    private static func image(at start: Substring.Index, in text: Substring) -> (path: String, end: Substring.Index)? {
        // `![alt](`: the alt text has no line break and no `]` of its own.
        let altStart = text.index(start, offsetBy: 2)
        guard let close = text[altStart...].firstIndex(where: { $0 == "]" || $0.isNewline }), text[close] == "]" else { return nil }
        let targetOpen = text.index(after: close)
        guard targetOpen < text.endIndex, text[targetOpen] == "(" else { return nil }
        var index = text.index(after: targetOpen)
        while index < text.endIndex, text[index] == " " { index = text.index(after: index) }
        guard index < text.endIndex else { return nil }

        var target: String
        if text[index] == "<" {
            // `<target with spaces>`
            guard let end = text[index...].firstIndex(where: { $0 == ">" || $0.isNewline }), text[end] == ">" else { return nil }
            target = String(text[text.index(after: index)..<end])
            index = text.index(after: end)
        } else {
            let end = text[index...].firstIndex(where: { $0 == ")" || $0.isWhitespace }) ?? text.endIndex
            target = String(text[index..<end])
            index = end
        }
        // An optional title, then the closing parenthesis.
        guard let closing = text[index...].firstIndex(of: ")"), !text[index..<closing].contains("\n") else { return nil }
        let between = text[index..<closing].trimmingCharacters(in: .whitespaces)
        guard between.isEmpty || isTitle(between) else { return nil }

        guard let path = hostPath(of: target) else { return nil }
        return (path, text.index(after: closing))
    }

    private static func isTitle(_ text: String) -> Bool {
        guard let first = text.first, let last = text.last, text.count >= 2 else { return false }
        return (first == "\"" && last == "\"") || (first == "'" && last == "'") || (first == "(" && last == ")")
    }

    /// `target` as an absolute path (or `~/…`) of the host when it is a picture's: percent escapes decoded, `file://` removed.
    private static func hostPath(of target: String) -> String? {
        var value = target.removingPercentEncoding ?? target
        if value.hasPrefix("file://") { value = String(value.dropFirst("file://".count)) }
        guard value.hasPrefix("/") || value.hasPrefix("~/") else { return nil }
        let name = value.split(separator: "/").last.map(String.init) ?? ""
        guard let dot = name.lastIndex(of: "."), extensions.contains(name[name.index(after: dot)...].lowercased()) else { return nil }
        return value
    }
}
