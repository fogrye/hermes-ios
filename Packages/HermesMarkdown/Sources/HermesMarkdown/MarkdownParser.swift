import Foundation

/// Block-level Markdown parser (GitHub-flavoured subset) tuned for streamed chat output.
///
/// - Linear in the input size: every line is classified with bounded byte scans, containers
///   (quotes, list items) re-parse only their own slice, and nesting is capped.
/// - Tolerant of partial input: an unterminated fence/`$$` block becomes a code block that runs
///   to the end of its container, and a table header without a complete delimiter row stays a
///   paragraph.
public enum MarkdownParser {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        if markdown.isEmpty { return [] }
        if let reply = rawHTMLDocument(in: markdown) {
            return [.codeBlock(language: "html", code: reply.document)] + parse(reply.rest)
        }
        let bytes = Array(markdown.utf8)
        let lines = Bytes.splitLines(bytes)
        let blocks = BlockParser.parse(lines: lines, depth: 0).blocks
        // Desktop's transcript directives lift out of the prose around them (see `TranscriptDirectives`).
        return markdown.contains("::") ? TranscriptDirectives.expand(blocks) : blocks
    }

    /// A text that opens with an HTML document (`<!doctype html` or `<html`), written without a fence: the document
    /// (through `</html>`, or to the end while it is still being written) is one `html` block, so it is shown as a page
    /// like a fenced one; whatever follows `</html>` is Markdown again. Markdown would otherwise print the markup.
    static func rawHTMLDocument(in markdown: String) -> (document: String, rest: String)? {
        let trimmed = markdown.drop(while: \.isWhitespace)
        let head = trimmed.prefix(15).lowercased()
        guard head.hasPrefix("<!doctype html") || head.hasPrefix("<html") else { return nil }
        guard let end = trimmed.range(of: "</html>", options: .caseInsensitive) else { return (String(trimmed), "") }
        return (String(trimmed[..<end.upperBound]), String(trimmed[end.upperBound...]))
    }
}

// MARK: - Block parser

struct BlockParser {
    /// Containers deeper than this are rendered as plain paragraph text (stack-safety and
    /// protection against pathological `>>>>>…` / `- - - …` input).
    static let maxDepth = 24

    struct Result {
        var blocks: [MarkdownBlock]
        /// A blank line separated two direct children (drives list looseness).
        var blankBetweenBlocks: Bool
    }

    static func parse(lines: [Line], depth: Int) -> Result {
        var blocks: [MarkdownBlock] = []
        var sawBlank = false
        var blankBetween = false
        var i = 0

        func add(_ block: MarkdownBlock) {
            if !blocks.isEmpty, sawBlank { blankBetween = true }
            sawBlank = false
            blocks.append(block)
        }

        while i < lines.count {
            let line = lines[i]
            let (columns, index) = Bytes.indent(line)
            if index == line.endIndex {
                sawBlank = true
                i += 1
            } else if columns >= 4 {
                let code = parseIndentedCode(lines: lines, start: i)
                add(code.block)
                i = code.next
            } else if let parsed = parseBlock(lines: lines, start: i, first: line[index], depth: depth) {
                add(parsed.block)
                i = parsed.next
            } else {
                let (paragraphBlocks, next) = parseParagraph(lines: lines, start: i, depth: depth)
                for block in paragraphBlocks { add(block) }
                i = next
            }
        }
        return Result(blocks: blocks, blankBetweenBlocks: blankBetween)
    }

    /// Parses the non-paragraph block that starts at `lines[start]` (whose first non-space byte is
    /// `first`), or returns `nil` when the line begins a paragraph.
    static func parseBlock(
        lines: [Line],
        start: Int,
        first: UInt8,
        depth: Int
    ) -> (block: MarkdownBlock, next: Int)? {
        let line = lines[start]
        switch first {
        case Bytes.hash:
            if let heading = atxHeading(line) { return (heading, start + 1) }
        case Bytes.backtick, Bytes.tilde:
            if let fence = openingFence(line) { return parseFence(lines: lines, start: start, fence: fence) }
        case Bytes.greaterThan:
            if depth < maxDepth { return parseQuote(lines: lines, start: start, depth: depth) }
        case Bytes.dollar, Bytes.backslash:
            if let math = parseMath(lines: lines, start: start) { return math }
        default:
            break
        }
        if isThematicBreak(line) { return (.thematicBreak, start + 1) }
        if depth < maxDepth, let marker = listMarker(line) {
            return parseList(lines: lines, start: start, first: marker, depth: depth)
        }
        return nil
    }

    // MARK: Quotes

    /// Removes a quote marker (`>` plus one optional space); `nil` when the line has none.
    static func stripQuoteMarker(_ line: Line) -> Line? {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex, line[index] == Bytes.greaterThan else { return nil }
        var j = index + 1
        if j < line.endIndex, Bytes.isSpace(line[j]) { j += 1 }
        return line[j...]
    }

    static func parseQuote(lines: [Line], start: Int, depth: Int) -> (MarkdownBlock, Int) {
        var inner: [Line] = []
        var tracker = ParagraphTracker()
        var j = start
        while j < lines.count {
            let l = lines[j]
            if let stripped = stripQuoteMarker(l) {
                inner.append(stripped)
                tracker.consume(stripped)
            } else if tracker.prevParagraph, !Bytes.isBlank(l), !startsBlock(l, rule: .any) {
                // Lazy continuation of the quote's open paragraph.
                inner.append(l)
            } else {
                break
            }
            j += 1
        }
        let result = parse(lines: inner, depth: depth + 1)
        return (.quote(result.blocks), j)
    }

    /// Tracks whether the last line of a container's content is paragraph text, which decides
    /// whether an unmarked following line is a lazy continuation.
    struct ParagraphTracker {
        var fence: Fence?
        var inMath: MathDelimiter?
        var prevParagraph = false

        mutating func consume(_ line: Line) {
            if let f = fence {
                if isClosingFence(line, f) { fence = nil }
                prevParagraph = false
                return
            }
            if let delimiter = inMath {
                if delimiter.isClosing(Bytes.trimmed(line)) { inMath = nil }
                prevParagraph = false
                return
            }
            if Bytes.isBlank(line) {
                prevParagraph = false
                return
            }
            let (columns, _) = Bytes.indent(line)
            if columns >= 4 {
                // Indented code when no paragraph is open, continuation otherwise.
                return
            }
            if let f = openingFence(line) {
                fence = f
                prevParagraph = false
            } else if let math = mathOpening(line) {
                if case .multiline = math.opening { inMath = math.delimiter }
                prevParagraph = false
            } else if isThematicBreak(line) || atxHeading(line) != nil {
                prevParagraph = false
            } else if prevParagraph, setextLevel(line) != nil {
                prevParagraph = false
            } else {
                prevParagraph = true
            }
        }
    }
}
