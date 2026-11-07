import Foundation

// List markers, list items and GFM task-list markers.
extension BlockParser {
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
        case Bytes.dollar, Bytes.backslash:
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
        // The first three bytes are ASCII, so dropping three scalars drops exactly those bytes.
        let rest = String(text.unicodeScalars.dropFirst(3))
        let trimmed = rest.drop(while: { $0 == " " || $0 == "\n" })
        return (checked, String(trimmed))
    }
}
