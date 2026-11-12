import Foundation

/// A Hermes Desktop transcript directive in a reply: `::preview{file="chart.html"}`. Desktop's core registers exactly one
/// (`preview`); every other `::name{…}` is a plugin's (`apps/desktop/src/lib/transcript-directives.ts`) and, with no plugin to
/// claim it, stays the text it was, so it is not a directive here either.
public struct MarkdownDirective: Hashable, Sendable {
    /// The directive's name (`preview`).
    public var name: String
    /// The `key="value"` pairs, keys lowercased, values as written (untrusted model output).
    public var attributes: [String: String]
    /// What the reply wrote, from `::` through the closing brace (or to the end of the text while it is still open).
    public var source: String
    /// The text ends inside the directive, so it is not known yet: while the reply streams it is held back (nothing shows,
    /// not even raw text) and a settled text shows it as it was written.
    public var isOpen: Bool

    public init(name: String, attributes: [String: String], source: String, isOpen: Bool = false) {
        self.name = name
        self.attributes = attributes
        self.source = source
        self.isOpen = isOpen
    }

    /// The `file` a preview names (a path on the host or an address), `nil` for anything else or an empty one.
    public var previewFile: String? {
        guard name == TranscriptDirectives.previewName, let file = attributes["file"], !file.isEmpty else { return nil }
        return file
    }

    /// The page height a preview asks for, in points (Desktop's `directiveFrameHeight`: a whole number, held to 120…1200).
    public var previewHeight: Int? {
        name == TranscriptDirectives.previewName ? PreviewDirective.height(fromAttribute: attributes["height"]) : nil
    }
}

/// How a preview directive is sized and what its `file` names.
public enum PreviewDirective {
    /// Desktop's band for the `height` attribute and its starting height.
    public static let minHeight = 120
    public static let maxHeight = 1200
    public static let defaultHeight = 280

    /// Desktop's `directiveFrameHeight`: `nil` unless the value is a whole number, else held to `minHeight…maxHeight`.
    public static func height(fromAttribute raw: String?) -> Int? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let value: Double
        if let whole = Int(text) {
            value = Double(whole)
        } else if let number = Double(text), number.isFinite, number == number.rounded() {
            value = number
        } else {
            return nil
        }
        return Int(min(Double(maxHeight), max(Double(minHeight), value)))
    }

    /// What `file` names, as Desktop's `localPreviewTarget` reads it.
    public enum Target: Hashable, Sendable {
        /// `http(s)://…`: an address, not a file (Desktop shows the preview card, which opens it in its pane).
        case web(URL)
        /// An HTML file (`.html`, `.htm`, `.xhtml`), shown live in the reply. The path as written (maybe relative).
        case page(path: String)
        /// Any other file: Desktop's file card.
        case file(path: String)
    }

    /// `nil` for an empty value.
    public static func target(of raw: String) -> Target? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("`") { value.removeFirst() }
        if value.hasSuffix("`") { value.removeLast() }
        guard !value.isEmpty else { return nil }
        let lower = value.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: value).map(Target.web) ?? .file(path: value)
        }
        var path = value
        if lower.hasPrefix("file://") {
            // A URL that does not parse keeps its text undecoded.
            path = URL(string: value)?.path ?? String(value.dropFirst("file://".count))
        }
        return isPage(path) ? .page(path: path) : .file(path: path)
    }

    /// Desktop's `HTML_FILE_RE`: `.html`, `.htm`, `.xhtml`.
    public static func isPage(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "html" || ext == "htm" || ext == "xhtml"
    }
}

/// Finds the transcript directives in a paragraph and splits it into its prose and the directives, in the order written.
///
/// Desktop's grammar (`segmentTranscriptDirectives`), where this differs is noted:
/// - `::name{…}` where `::` starts a word (after white space or at the start), so `std::vector` is not one; the name is
///   `[a-z][a-z0-9-]*`; the body holds no braces and is at most 2048 bytes;
/// - attributes are `key="value"` or `key='value'`; an unquoted value is no attribute;
/// - a directive no one claimed stays prose (here only `preview`, which needs the braces: a bare `::preview` is a word);
/// - a directive in an inline code span is code.
///
/// Where Desktop leaves a half-written directive as text, a text that is still streaming holds it back: an open
/// `::preview{file="…` (or a start of one: `::`, `::pre`) at the very end of the text is an open `MarkdownDirective`.
public enum TranscriptDirectives {
    public static let previewName = "preview"
    /// The names a directive is drawn for.
    public static let claimedNames: Set<String> = [previewName]
    /// Desktop's `DIRECTIVE_BODY_MAX`.
    static let bodyLimit = 2048

    /// The text of bytes cut at ASCII ones (`::`, `}`, a quote), so always valid UTF-8.
    private static func text(_ bytes: ArraySlice<UInt8>) -> String { String(validating: bytes, as: UTF8.self) ?? "" }

    public enum Segment: Hashable, Sendable {
        case text(String)
        case directive(MarkdownDirective)
    }

    /// The segments of `text` when it holds a claimed directive (complete, or open when `endsText`), `nil` otherwise. Text
    /// segments are trimmed and never empty.
    public static func segments(in text: String, endsText: Bool = false) -> [Segment]? {
        guard text.contains("::") else { return nil }
        let bytes = Array(text.utf8)
        var scanner = DirectiveScanner(bytes: bytes)
        scanner.scan()
        if endsText { scanner.holdOpenTail() }
        guard scanner.foundDirective else { return nil }
        scanner.finish()
        return scanner.segments
    }

    /// `blocks` with every paragraph that holds a claimed directive split into prose and `.directive` blocks. A preview with
    /// no file is dropped (Desktop draws nothing for it). `endsText`: the blocks end the whole text, so a directive still
    /// being written at the end of the last top-level paragraph is open.
    public static func expand(_ blocks: [MarkdownBlock], endsText: Bool = true) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        out.reserveCapacity(blocks.count)
        for (index, block) in blocks.enumerated() {
            let last = endsText && index == blocks.count - 1
            switch block {
            case .paragraph(let text):
                guard let segments = segments(in: text, endsText: last) else {
                    out.append(block)
                    continue
                }
                for segment in segments {
                    switch segment {
                    case .text(let prose): out.append(.paragraph(text: prose))
                    case .directive(let directive):
                        if directive.isOpen || directive.previewFile != nil { out.append(.directive(directive)) }
                    }
                }
            case .quote(let inner):
                out.append(.quote(expand(inner, endsText: false)))
            case .list(var list):
                for item in list.items.indices {
                    list.items[item].blocks = expand(list.items[item].blocks, endsText: false)
                }
                out.append(.list(list))
            default:
                out.append(block)
            }
        }
        return out
    }

    // MARK: Scanner

    private struct DirectiveScanner {
        let bytes: [UInt8]
        var segments: [Segment] = []
        var foundDirective = false
        private var cursor = 0
        private var codeSpans: [Range<Int>] = []

        init(bytes: [UInt8]) {
            self.bytes = bytes
            codeSpans = Self.codeSpans(in: bytes)
        }

        mutating func scan() {
            let count = bytes.count
            var index = 0
            while index + 1 < count {
                guard bytes[index] == Byte.colon, bytes[index + 1] == Byte.colon, startsWord(at: index), !inCode(index),
                      let match = completeDirective(at: index)
                else {
                    index += 1
                    continue
                }
                appendText(upTo: index)
                segments.append(.directive(match.directive))
                foundDirective = true
                cursor = match.end
                index = match.end
            }
        }

        /// A directive that is still being written at the very end of the text: held open instead of printed.
        mutating func holdOpenTail() {
            let count = bytes.count
            let lowest = max(cursor, count - (Self.openPrefix.count + TranscriptDirectives.bodyLimit + 1))
            var index = count - 2
            while index >= lowest {
                if bytes[index] == Byte.colon, bytes[index + 1] == Byte.colon, startsWord(at: index), !inCode(index),
                   isOpenTail(from: index) {
                    appendText(upTo: index)
                    let source = TranscriptDirectives.text(bytes[index...])
                    segments.append(.directive(MarkdownDirective(
                        name: TranscriptDirectives.previewName, attributes: [:], source: source, isOpen: true
                    )))
                    foundDirective = true
                    cursor = count
                    return
                }
                index -= 1
            }
        }

        /// The prose after the last directive.
        mutating func finish() { appendText(upTo: bytes.count) }

        // MARK: Pieces

        private static let openPrefix = Array("::preview{".utf8)

        private func isOpenTail(from start: Int) -> Bool {
            let tail = bytes[start...]
            let prefix = Self.openPrefix
            if tail.count <= prefix.count { return tail.elementsEqual(prefix.prefix(tail.count)) }
            guard tail.starts(with: prefix) else { return false }
            return !tail.dropFirst(prefix.count).contains { $0 == Byte.openBrace || $0 == Byte.closeBrace }
                && tail.count - prefix.count <= TranscriptDirectives.bodyLimit
        }

        private func startsWord(at index: Int) -> Bool { index == 0 || Byte.isSpace(bytes[index - 1]) }

        private func inCode(_ index: Int) -> Bool { codeSpans.contains { $0.contains(index) } }

        private mutating func appendText(upTo end: Int) {
            guard end > cursor else { return }
            let text = TranscriptDirectives.text(bytes[cursor..<end])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { segments.append(.text(text)) }
        }

        /// `::preview{…}` at `start`, with its end; `nil` for another name, no brace, a brace in the body, or no closing one.
        private func completeDirective(at start: Int) -> (directive: MarkdownDirective, end: Int)? {
            let count = bytes.count
            var nameEnd = start + 2
            guard nameEnd < count, Byte.isLower(bytes[nameEnd]) else { return nil }
            nameEnd += 1
            while nameEnd < count, nameEnd - (start + 2) < 64, Byte.isNameByte(bytes[nameEnd]) { nameEnd += 1 }
            let name = TranscriptDirectives.text(bytes[(start + 2)..<nameEnd])
            guard TranscriptDirectives.claimedNames.contains(name), nameEnd < count, bytes[nameEnd] == Byte.openBrace
            else { return nil }
            let bodyStart = nameEnd + 1
            let limit = min(count, bodyStart + TranscriptDirectives.bodyLimit + 1)
            var close = bodyStart
            while close < limit, bytes[close] != Byte.closeBrace {
                if bytes[close] == Byte.openBrace { return nil }
                close += 1
            }
            guard close < limit, close - bodyStart <= TranscriptDirectives.bodyLimit else { return nil }
            let attributes = Self.attributes(in: bytes[bodyStart..<close])
            let source = TranscriptDirectives.text(bytes[start...close])
            return (MarkdownDirective(name: name, attributes: attributes, source: source), close + 1)
        }

        /// Desktop's `/([a-z][\w-]{0,63})=(?:"([^"]*)"|'([^']*)')/gi`: the last of a repeated key wins; an `<https://…>`
        /// value (models copy the autolink form) is the address inside.
        private static func attributes(in body: ArraySlice<UInt8>) -> [String: String] {
            var result: [String: String] = [:]
            var index = body.startIndex
            while index < body.endIndex {
                guard Byte.isLetter(body[index]) else {
                    index += 1
                    continue
                }
                var keyEnd = index + 1
                while keyEnd < body.endIndex, Byte.isWordByte(body[keyEnd]) { keyEnd += 1 }
                guard keyEnd - index <= 64, keyEnd < body.endIndex, body[keyEnd] == Byte.equals,
                      keyEnd + 1 < body.endIndex, body[keyEnd + 1] == Byte.doubleQuote || body[keyEnd + 1] == Byte.singleQuote,
                      let close = body[(keyEnd + 2)...].firstIndex(of: body[keyEnd + 1])
                else {
                    index = keyEnd
                    continue
                }
                let key = TranscriptDirectives.text(body[index..<keyEnd]).lowercased()
                result[key] = unwrapAutolink(TranscriptDirectives.text(body[(keyEnd + 2)..<close]))
                index = close + 1
            }
            return result
        }

        private static func unwrapAutolink(_ value: String) -> String {
            guard value.hasPrefix("<"), value.hasSuffix(">"), value.count > 2 else { return value }
            let inner = value.dropFirst().dropLast()
            let lower = inner.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://"),
                  !inner.contains(where: { $0 == "<" || $0 == ">" || $0.isWhitespace })
            else { return value }
            return String(inner)
        }

        /// The ranges of the inline code spans (a run of backticks through the next run of the same length).
        private static func codeSpans(in bytes: [UInt8]) -> [Range<Int>] {
            var runs: [(start: Int, length: Int)] = []
            var index = 0
            while index < bytes.count {
                guard bytes[index] == Byte.backtick else {
                    index += 1
                    continue
                }
                var end = index
                while end < bytes.count, bytes[end] == Byte.backtick { end += 1 }
                runs.append((index, end - index))
                index = end
            }
            guard runs.count >= 2 else { return [] }
            var spans: [Range<Int>] = []
            var open = 0
            while open < runs.count {
                var close = open + 1
                while close < runs.count, runs[close].length != runs[open].length { close += 1 }
                if close < runs.count {
                    spans.append(runs[open].start..<(runs[close].start + runs[close].length))
                    open = close + 1
                } else {
                    open += 1
                }
            }
            return spans
        }
    }

    private enum Byte {
        static let colon = UInt8(ascii: ":")
        static let openBrace = UInt8(ascii: "{")
        static let closeBrace = UInt8(ascii: "}")
        static let equals = UInt8(ascii: "=")
        static let doubleQuote = UInt8(ascii: "\"")
        static let singleQuote = UInt8(ascii: "'")
        static let backtick = UInt8(ascii: "`")

        static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
        static func isLower(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte) }
        static func isLetter(_ byte: UInt8) -> Bool { isLower(byte) || (0x41...0x5A).contains(byte) }
        static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
        static func isNameByte(_ byte: UInt8) -> Bool { isLower(byte) || isDigit(byte) || byte == UInt8(ascii: "-") }
        /// Regex `\w` or `-`.
        static func isWordByte(_ byte: UInt8) -> Bool {
            isLetter(byte) || isDigit(byte) || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
        }
    }
}
