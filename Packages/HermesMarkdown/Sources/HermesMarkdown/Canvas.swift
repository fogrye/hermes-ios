import Foundation

/// One state of a page: the source as the model wrote it at some point of the chat.
public struct CanvasVersion: Identifiable, Hashable, Sendable {
    public var id: String
    public var source: String
    public var date: Date?
    /// What the host app needs to take the reader back to where this version was written (the transcript row).
    public var anchor: String?

    public init(id: String, source: String, date: Date? = nil, anchor: String? = nil) {
        self.id = id
        self.source = source
        self.date = date
        self.anchor = anchor
    }

    /// The key of this version's network choice (`HTMLNetworkChoices.pageKey`).
    public func key(kind: HTMLSandbox.Kind) -> String { HTMLNetworkChoices.pageKey(kind: kind, source: source) }
}

/// A page the agent presents, with every version the chat wrote of it: what the canvas viewer shows (an html or svg page,
/// not a file). Versions are oldest first and never empty.
public struct CanvasDocument: Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: HTMLSandbox.Kind
    public var title: String
    public var versions: [CanvasVersion]

    public init(id: String, kind: HTMLSandbox.Kind, title: String, versions: [CanvasVersion]) {
        precondition(!versions.isEmpty, "a canvas has at least one version")
        self.id = id
        self.kind = kind
        self.title = title
        self.versions = versions
    }

    /// A page seen on its own (a block of a reply that no other turn revised, or nothing is known of): one version, titled
    /// from its own markup.
    public static func single(kind: HTMLSandbox.Kind, source: String) -> Self {
        let key = HTMLNetworkChoices.pageKey(kind: kind, source: source)
        return Self(
            id: key, kind: kind, title: HTMLSandbox.displayTitle(of: source, kind: kind),
            versions: [CanvasVersion(id: key, source: source)]
        )
    }

    /// The index of the version whose text is `source` (compared as `HTMLNetworkChoices.pageKey` does), else the newest.
    public func index(ofSource source: String) -> Int {
        let key = HTMLNetworkChoices.pageKey(kind: kind, source: source)
        return versions.lastIndex { $0.key(kind: kind) == key } ?? versions.count - 1
    }
}

public extension HTMLSandbox {
    /// What an untitled page is called.
    static func fallbackTitle(for kind: Kind) -> String { kind == .svg ? "Untitled drawing" : "Untitled page" }

    /// The page's own name: its `<title>`, else its first heading (`<h1>`…`<h6>`, in document order). An SVG is named by
    /// its `<title>` only. `nil` when the markup has none. At most 80 characters; tags removed, entities decoded, white space
    /// collapsed. Only the start of a long page is looked at: a name that is not near the top is not the page's name.
    static func title(of source: String, kind: Kind) -> String? {
        let head = source.count > titleScanLimit ? String(source.prefix(titleScanLimit)) : source
        if let title = elementText(matching: titlePattern, in: head) { return title }
        guard kind == .html else { return nil }
        return elementText(matching: headingPattern, in: head)
    }

    /// `title(of:kind:)`, or the fallback name of an untitled page.
    static func displayTitle(of source: String, kind: Kind) -> String {
        title(of: source, kind: kind) ?? fallbackTitle(for: kind)
    }

    private static let titleScanLimit = 24_000
    private static let titlePattern = #"<title(?:\s[^>]*)?>"#
    private static let headingPattern = #"<h[1-6](?:\s[^>]*)?>"#

    /// The text of the first element opened by `pattern` that has any, up to its closing tag.
    private static func elementText(matching pattern: String, in html: String) -> String? {
        var from = html.startIndex
        for _ in 0..<8 {
            guard let open = html.range(of: pattern, options: [.regularExpression, .caseInsensitive], range: from..<html.endIndex)
            else { return nil }
            let name = html[html.index(after: open.lowerBound)...].prefix { $0.isLetter || $0.isNumber }.lowercased()
            let end = html.range(of: "</\(name)", options: .caseInsensitive, range: open.upperBound..<html.endIndex)?.lowerBound
                ?? html.endIndex
            if let text = plainText(String(html[open.upperBound..<end])) { return text }
            from = open.upperBound
        }
        return nil
    }

    /// Markup removed, entities decoded, white space collapsed; `nil` when nothing is left.
    private static func plainText(_ markup: String) -> String? {
        var text = ""
        var inTag = false
        for character in markup {
            if character == "<" {
                inTag = true
            } else if character == ">", inTag {
                inTag = false
            } else if !inTag {
                text.append(character)
            }
        }
        let collapsed = decodeEntities(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : String(collapsed.prefix(80))
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "—", "ndash": "–", "hellip": "…",
        "copy": "©", "middot": "·", "bull": "•", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "trade": "™", "reg": "®",
    ]

    /// `&amp;`, `&#39;`, `&#x1F600;`: the references a page title or heading is likely to hold.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                result.append(character)
                index = text.index(after: index)
                continue
            }
            let name = String(text[text.index(after: index)..<semicolon])
            if let value = namedEntities[name.lowercased()] {
                result += value
            } else if name.hasPrefix("#"), let scalar = scalar(ofReference: name) {
                result.unicodeScalars.append(scalar)
            } else {
                result.append(contentsOf: text[index...semicolon])
            }
            index = text.index(after: semicolon)
        }
        return result
    }

    private static func scalar(ofReference name: String) -> Unicode.Scalar? {
        let digits = name.dropFirst()
        let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return value.flatMap(Unicode.Scalar.init)
    }
}
