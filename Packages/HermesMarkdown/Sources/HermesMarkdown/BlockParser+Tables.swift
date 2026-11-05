import Foundation

// Paragraphs (with setext headings) and GFM tables.
extension BlockParser {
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
        splitCellBytes(line).map { Bytes.string($0[...]) }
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
            if backslashes.isMultiple(of: 2) { s = s.dropLast() }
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
