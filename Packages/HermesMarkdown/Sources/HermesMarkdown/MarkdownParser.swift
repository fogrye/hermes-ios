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
        let bytes = Array(markdown.utf8)
        let lines = Bytes.splitLines(bytes)
        return BlockParser.parse(lines: lines, depth: 0).blocks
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
        let n = lines.count
        var i = 0

        func add(_ block: MarkdownBlock) {
            if !blocks.isEmpty, sawBlank { blankBetween = true }
            sawBlank = false
            blocks.append(block)
        }

        while i < n {
            let line = lines[i]
            let (columns, index) = Bytes.indent(line)
            if index == line.endIndex {
                sawBlank = true
                i += 1
                continue
            }

            // Indented code block.
            if columns >= 4 {
                var j = i
                var end = i
                while j < n {
                    let l = lines[j]
                    let (c, idx) = Bytes.indent(l)
                    if idx == l.endIndex {
                        j += 1
                    } else if c >= 4 {
                        j += 1
                        end = j
                    } else {
                        break
                    }
                }
                var code = ""
                for k in i..<end {
                    if k > i { code += "\n" }
                    code += Bytes.string(Bytes.strip(lines[k], columns: 4))
                }
                add(.codeBlock(language: nil, code: code))
                i = end
                continue
            }

            switch line[index] {
            case Bytes.hash:
                if let heading = atxHeading(line) {
                    add(heading)
                    i += 1
                    continue
                }
            case Bytes.backtick, Bytes.tilde:
                if let fence = openingFence(line) {
                    var content: [String] = []
                    var j = i + 1
                    while j < n {
                        if isClosingFence(lines[j], fence) {
                            j += 1
                            break
                        }
                        content.append(Bytes.string(Bytes.strip(lines[j], columns: fence.indent)))
                        j += 1
                    }
                    add(.codeBlock(language: fence.language, code: content.joined(separator: "\n")))
                    i = j
                    continue
                }
            case Bytes.greaterThan:
                if depth < maxDepth {
                    let (block, next) = parseQuote(lines: lines, start: i, depth: depth)
                    add(block)
                    i = next
                    continue
                }
            case Bytes.dollar:
                if let math = parseMath(lines: lines, start: i) {
                    add(math.block)
                    i = math.next
                    continue
                }
            default:
                break
            }

            if isThematicBreak(line) {
                add(.thematicBreak)
                i += 1
                continue
            }

            if depth < maxDepth, let marker = listMarker(line) {
                let (block, next) = parseList(lines: lines, start: i, first: marker, depth: depth)
                add(block)
                i = next
                continue
            }

            let (paragraphBlocks, next) = parseParagraph(lines: lines, start: i, depth: depth)
            for block in paragraphBlocks { add(block) }
            i = next
        }
        return Result(blocks: blocks, blankBetweenBlocks: blankBetween)
    }

    // MARK: Headings

    static func atxHeading(_ line: Line) -> MarkdownBlock? {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex, line[index] == Bytes.hash else { return nil }
        var j = index
        while j < line.endIndex, line[j] == Bytes.hash { j += 1 }
        let level = j - index
        guard level >= 1, level <= 6 else { return nil }
        if j < line.endIndex, !Bytes.isSpace(line[j]) { return nil }
        var text = Bytes.trimmed(line[j...])
        if let last = text.last, last == Bytes.hash {
            var k = text.endIndex
            while k > text.startIndex, text[k - 1] == Bytes.hash { k -= 1 }
            if k == text.startIndex || Bytes.isSpace(text[k - 1]) {
                text = Bytes.trimmed(text[text.startIndex..<k])
            }
        }
        return .heading(level: level, text: Bytes.string(text))
    }

    /// `1` for `===`, `2` for `---` (no inner spaces, at most 3 spaces of indent).
    static func setextLevel(_ line: Line) -> Int? {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex else { return nil }
        let c = line[index]
        guard c == Bytes.equals || c == Bytes.dash else { return nil }
        var j = index
        while j < line.endIndex, line[j] == c { j += 1 }
        while j < line.endIndex {
            if !Bytes.isSpace(line[j]) { return nil }
            j += 1
        }
        return c == Bytes.equals ? 1 : 2
    }

    static func isThematicBreak(_ line: Line) -> Bool {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex else { return false }
        let c = line[index]
        guard c == Bytes.dash || c == Bytes.star || c == Bytes.underscore else { return false }
        var count = 0
        for b in line[index...] {
            if b == c {
                count += 1
            } else if !Bytes.isSpace(b) {
                return false
            }
        }
        return count >= 3
    }

    // MARK: Fences

    struct Fence {
        let char: UInt8
        let length: Int
        let indent: Int
        let language: String?
    }

    static func openingFence(_ line: Line) -> Fence? {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex else { return nil }
        let c = line[index]
        guard c == Bytes.backtick || c == Bytes.tilde else { return nil }
        var j = index
        while j < line.endIndex, line[j] == c { j += 1 }
        let length = j - index
        guard length >= 3 else { return nil }
        let info = Bytes.trimmed(line[j...])
        if c == Bytes.backtick, Bytes.contains(info, Bytes.backtick) { return nil }
        var k = info.startIndex
        while k < info.endIndex, !Bytes.isSpace(info[k]) { k += 1 }
        let word = info[info.startIndex..<k]
        return Fence(char: c, length: length, indent: columns, language: word.isEmpty ? nil : Bytes.string(word))
    }

    static func isClosingFence(_ line: Line, _ fence: Fence) -> Bool {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex, line[index] == fence.char else { return false }
        var j = index
        while j < line.endIndex, line[j] == fence.char { j += 1 }
        guard j - index >= fence.length else { return false }
        while j < line.endIndex {
            if !Bytes.isSpace(line[j]) { return false }
            j += 1
        }
        return true
    }

    // MARK: Math

    enum MathOpening {
        case single(String)
        case multiline(indent: Int)
    }

    static func mathOpening(_ line: Line) -> MathOpening? {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index + 1 < line.endIndex,
              line[index] == Bytes.dollar, line[index + 1] == Bytes.dollar else { return nil }
        let rest = Bytes.trimmed(line[(index + 2)...])
        if rest.isEmpty { return .multiline(indent: columns) }
        if rest.count >= 2, rest[rest.endIndex - 1] == Bytes.dollar, rest[rest.endIndex - 2] == Bytes.dollar {
            let content = Bytes.trimmed(rest[rest.startIndex..<(rest.endIndex - 2)])
            return .single(Bytes.string(content))
        }
        return nil
    }

    static func parseMath(lines: [Line], start: Int) -> (block: MarkdownBlock, next: Int)? {
        guard let opening = mathOpening(lines[start]) else { return nil }
        switch opening {
        case .single(let content):
            return (.codeBlock(language: "math", code: content), start + 1)
        case .multiline(let indent):
            var content: [String] = []
            var j = start + 1
            while j < lines.count {
                let l = lines[j]
                let t = Bytes.trimmed(l)
                if t.count >= 2, t[t.endIndex - 1] == Bytes.dollar, t[t.endIndex - 2] == Bytes.dollar {
                    let before = Bytes.trimmed(t[t.startIndex..<(t.endIndex - 2)])
                    if !before.isEmpty { content.append(Bytes.string(before)) }
                    j += 1
                    break
                }
                content.append(Bytes.string(Bytes.strip(l, columns: indent)))
                j += 1
            }
            return (.codeBlock(language: "math", code: content.joined(separator: "\n")), j)
        }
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
        var inMath = false
        var prevParagraph = false

        mutating func consume(_ line: Line) {
            if let f = fence {
                if isClosingFence(line, f) { fence = nil }
                prevParagraph = false
                return
            }
            if inMath {
                let t = Bytes.trimmed(line)
                if t.count >= 2, t[t.endIndex - 1] == Bytes.dollar, t[t.endIndex - 2] == Bytes.dollar {
                    inMath = false
                }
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
                if case .multiline = math { inMath = true }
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

    // MARK: Lists

    struct ListMarker {
        let ordered: Bool
        let number: Int
        let delimiter: UInt8
        /// Column where item content starts (relative to the line start).
        let contentIndent: Int
        /// Byte index in the line where the first line's content starts.
        let contentStart: Int
        let isEmpty: Bool
    }

    static func listMarker(_ line: Line) -> ListMarker? {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex else { return nil }
        let c = line[index]
        var i = index
        var col = columns
        var ordered = false
        var number = 0
        var delimiter = c
        if c == Bytes.dash || c == Bytes.plus || c == Bytes.star {
            i += 1
            col += 1
        } else if Bytes.isDigit(c) {
            var digits = 0
            while i < line.endIndex, Bytes.isDigit(line[i]) {
                digits += 1
                if digits > 9 { return nil }
                number = number * 10 + Int(line[i] - 0x30)
                i += 1
            }
            guard i < line.endIndex, line[i] == Bytes.dot || line[i] == Bytes.rightParen else { return nil }
            delimiter = line[i]
            i += 1
            col += digits + 1
            ordered = true
        } else {
            return nil
        }
        if i == line.endIndex {
            return ListMarker(ordered: ordered, number: number, delimiter: delimiter,
                              contentIndent: col + 1, contentStart: i, isEmpty: true)
        }
        guard Bytes.isSpace(line[i]) else { return nil }
        var j = i
        var c2 = col
        while j < line.endIndex, Bytes.isSpace(line[j]) {
            c2 += line[j] == Bytes.tab ? 4 - c2 % 4 : 1
            j += 1
        }
        if j == line.endIndex {
            return ListMarker(ordered: ordered, number: number, delimiter: delimiter,
                              contentIndent: col + 1, contentStart: line.endIndex, isEmpty: true)
        }
        if c2 - col >= 5 {
            // Five or more spaces: the content is indented code; only one space belongs to the marker.
            return ListMarker(ordered: ordered, number: number, delimiter: delimiter,
                              contentIndent: col + 1, contentStart: i + 1, isEmpty: false)
        }
        return ListMarker(ordered: ordered, number: number, delimiter: delimiter,
                          contentIndent: c2, contentStart: j, isEmpty: false)
    }

    static func listMarkerNotBreak(_ line: Line) -> ListMarker? {
        isThematicBreak(line) ? nil : listMarker(line)
    }

    static func sameKind(_ a: ListMarker, _ b: ListMarker) -> Bool {
        a.ordered == b.ordered && a.delimiter == b.delimiter
    }

    enum ListRule {
        /// Any list marker starts a block.
        case any
        /// CommonMark: only non-empty items, and ordered ones only when numbered 1, may interrupt a paragraph.
        case interruptingParagraph
    }

    /// Whether `line` would start a new block (used for paragraph interruption and lazy continuation).
    static func startsBlock(_ line: Line, rule: ListRule) -> Bool {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index < line.endIndex else { return false }
        switch line[index] {
        case Bytes.hash:
            if atxHeading(line) != nil { return true }
        case Bytes.backtick, Bytes.tilde:
            if openingFence(line) != nil { return true }
        case Bytes.greaterThan:
            return true
        case Bytes.dollar:
            if mathOpening(line) != nil { return true }
        default:
            break
        }
        if isThematicBreak(line) { return true }
        if let m = listMarker(line) {
            switch rule {
            case .any: return true
            case .interruptingParagraph: return !m.isEmpty && (!m.ordered || m.number == 1)
            }
        }
        return false
    }

    static func parseList(lines: [Line], start: Int, first: ListMarker, depth: Int) -> (MarkdownBlock, Int) {
        let n = lines.count
        var items: [MarkdownList.Item] = []
        var loose = false
        var marker = first
        var i = start

        while true {
            let indent = marker.contentIndent
            let firstLine = lines[i][marker.contentStart...]
            var content: [Line] = [firstLine]
            var tracker = ParagraphTracker()
            tracker.consume(firstLine)
            let firstEmpty = marker.isEmpty
            var pending = 0
            var j = i + 1

            scan: while j < n {
                let l = lines[j]
                let (columns, index) = Bytes.indent(l)
                if index == l.endIndex {
                    if firstEmpty, content.count == 1 { break scan }
                    pending += 1
                    j += 1
                    continue
                }
                if columns >= indent {
                    for _ in 0..<pending { content.append(Line()) }
                    pending = 0
                    let stripped = Bytes.strip(l, columns: indent)
                    content.append(stripped)
                    tracker.consume(stripped)
                    j += 1
                    continue
                }
                if pending == 0, tracker.prevParagraph, !startsBlock(l, rule: .any) {
                    content.append(l)
                    j += 1
                    continue
                }
                break scan
            }

            let endContent = j - pending
            let parsed = parse(lines: content, depth: depth + 1)
            var blocks = parsed.blocks
            if parsed.blankBetweenBlocks { loose = true }
            var checked: Bool?
            if case .paragraph(let text)? = blocks.first, let task = taskMarker(text) {
                checked = task.checked
                if task.rest.isEmpty {
                    blocks.removeFirst()
                } else {
                    blocks[0] = .paragraph(text: task.rest)
                }
            }
            items.append(MarkdownList.Item(checked: checked, blocks: blocks))

            var k = endContent
            while k < n, Bytes.isBlank(lines[k]) { k += 1 }
            if k < n, let next = listMarkerNotBreak(lines[k]), sameKind(next, first) {
                if k > endContent { loose = true }
                marker = next
                i = k
                continue
            }
            let list = MarkdownList(start: first.ordered ? first.number : nil, items: items, isLoose: loose)
            return (.list(list), endContent)
        }
    }

    /// `[ ] text` / `[x] text` at the start of an item's first paragraph.
    static func taskMarker(_ text: String) -> (checked: Bool, rest: String)? {
        let u = Array(text.utf8.prefix(4))
        guard u.count >= 3, u[0] == Bytes.leftBracket, u[2] == Bytes.rightBracket else { return nil }
        let checked: Bool
        switch u[1] {
        case Bytes.space: checked = false
        case 0x78, 0x58: checked = true
        default: return nil
        }
        if u.count == 4, u[3] != Bytes.space, u[3] != Bytes.newline { return nil }
        let rest = text.utf8.dropFirst(3)
        let restString = String(decoding: rest, as: UTF8.self)
        let trimmed = restString.drop(while: { $0 == " " || $0 == "\n" })
        return (checked, String(trimmed))
    }

    // MARK: Paragraphs and tables

    static func parseParagraph(lines: [Line], start: Int, depth: Int) -> ([MarkdownBlock], Int) {
        let n = lines.count
        var text: [Line] = []
        var j = start

        func paragraphBlock() -> MarkdownBlock {
            var s = ""
            for (k, l) in text.enumerated() {
                if k > 0 { s += "\n" }
                s += Bytes.string(Bytes.trimmed(l))
            }
            return .paragraph(text: s)
        }

        while j < n {
            let l = lines[j]
            if Bytes.isBlank(l) { break }
            if j > start {
                if let level = setextLevel(l) {
                    var s = ""
                    for (k, line) in text.enumerated() {
                        if k > 0 { s += " " }
                        s += Bytes.string(Bytes.trimmed(line))
                    }
                    return ([.heading(level: level, text: s)], j + 1)
                }
                if startsBlock(l, rule: .interruptingParagraph) { break }
            }
            if j + 1 < n, let table = parseTable(lines: lines, headerIndex: j) {
                var out: [MarkdownBlock] = []
                if !text.isEmpty { out.append(paragraphBlock()) }
                out.append(.table(table.table))
                return (out, table.next)
            }
            text.append(l)
            j += 1
        }
        return ([paragraphBlock()], j)
    }

    static func parseTable(lines: [Line], headerIndex: Int) -> (table: MarkdownTable, next: Int)? {
        let headerLine = lines[headerIndex]
        guard Bytes.contains(headerLine, Bytes.pipe) else { return nil }
        let delimiterLine = lines[headerIndex + 1]
        guard Bytes.contains(delimiterLine, Bytes.pipe),
              let alignments = delimiterRow(delimiterLine) else { return nil }
        let header = splitCells(headerLine)
        guard header.count == alignments.count else { return nil }

        var rows: [[String]] = []
        var k = headerIndex + 2
        while k < lines.count {
            let r = lines[k]
            if Bytes.isBlank(r) || !Bytes.contains(r, Bytes.pipe) || startsBlock(r, rule: .any) { break }
            var cells = splitCells(r)
            if cells.count > header.count {
                cells.removeLast(cells.count - header.count)
            } else if cells.count < header.count {
                cells.append(contentsOf: Array(repeating: "", count: header.count - cells.count))
            }
            rows.append(cells)
            k += 1
        }
        return (MarkdownTable(alignments: alignments, header: header, rows: rows), k)
    }

    static func delimiterRow(_ line: Line) -> [MarkdownTable.Alignment]? {
        let cells = splitCellBytes(line)
        var alignments: [MarkdownTable.Alignment] = []
        for cell in cells {
            guard !cell.isEmpty else { return nil }
            var s = cell.startIndex
            var e = cell.endIndex
            let left = cell[s] == Bytes.colon
            if left { s += 1 }
            var right = false
            if e > s, cell[e - 1] == Bytes.colon {
                right = true
                e -= 1
            }
            guard e > s else { return nil }
            for b in cell[s..<e] where b != Bytes.dash { return nil }
            alignments.append(left && right ? .center : (right ? .trailing : .leading))
        }
        return alignments.isEmpty ? nil : alignments
    }

    static func splitCells(_ line: Line) -> [String] {
        splitCellBytes(line).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Splits a table row on unescaped pipes. `\|` becomes `|`; leading/trailing pipes are optional.
    static func splitCellBytes(_ line: Line) -> [[UInt8]] {
        var s = Bytes.trimmed(line)
        if s.first == Bytes.pipe { s = s.dropFirst() }
        if s.last == Bytes.pipe {
            var backslashes = 0
            var k = s.endIndex - 1
            while k > s.startIndex, s[k - 1] == Bytes.backslash {
                backslashes += 1
                k -= 1
            }
            if backslashes % 2 == 0 { s = s.dropLast() }
        }
        var cells: [[UInt8]] = []
        var current: [UInt8] = []
        var i = s.startIndex
        while i < s.endIndex {
            let b = s[i]
            if b == Bytes.backslash, i + 1 < s.endIndex, s[i + 1] == Bytes.pipe {
                current.append(Bytes.pipe)
                i += 2
                continue
            }
            if b == Bytes.pipe {
                cells.append(trimBytes(current))
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(b)
            }
            i += 1
        }
        cells.append(trimBytes(current))
        return cells
    }

    private static func trimBytes(_ bytes: [UInt8]) -> [UInt8] {
        Array(Bytes.trimmed(bytes[...]))
    }
}
