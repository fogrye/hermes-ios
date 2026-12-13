import Foundation

/// Markdown tables are not read cell by cell: the header row is spoken in place of the table ("Model, Price.") so the
/// listener learns a table is on screen and what it compares, in the reply's own language (#86602).
extension SpeechText {
    private static let delimiterCell = pattern(#"^:?-{3,}:?\z"#)

    private struct TableRow {
        var blockquoteDepth: Int
        var cells: [String]
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static func isUnescapedPipe(_ row: [Unicode.Scalar], _ index: Int) -> Bool {
        var backslashes = 0
        var cursor = index - 1
        while cursor >= 0 && row[cursor] == "\\" {
            backslashes += 1
            cursor -= 1
        }
        return backslashes.isMultiple(of: 2)
    }

    private static func splitCells(_ row: [Unicode.Scalar]) -> [String] {
        var cells = [String]()
        var cellStart = 0
        for index in row.indices where row[index] == "|" && isUnescapedPipe(row, index) {
            cells.append(string(row[cellStart..<index]).trimmingCharacters(in: .whitespacesAndNewlines))
            cellStart = index + 1
        }
        cells.append(string(row[cellStart...]).trimmingCharacters(in: .whitespacesAndNewlines))
        return cells
    }

    private static func parseRow(_ line: String) -> TableRow? {
        var rest = Array(line.unicodeScalars)[...]
        var depth = 0
        while true {
            let indentation = rest.prefix { $0 == " " || $0 == "\t" }
            if indentation.contains("\t") || indentation.count > 3 { return nil }
            rest = rest.dropFirst(indentation.count)
            guard rest.first == ">" else { break }
            depth += 1
            rest = rest.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
        }
        var row = Array(rest)
        while let last = row.last, last.properties.isWhitespace { row.removeLast() }
        let pipes = row.indices.filter { row[$0] == "|" && isUnescapedPipe(row, $0) }
        guard let firstPipe = pipes.first, let lastPipe = pipes.last else { return nil }
        let leading = firstPipe == 0
        let trailing = lastPipe == row.count - 1
        if leading { row.removeFirst() }
        if trailing && !row.isEmpty { row.removeLast() }
        let cells = splitCells(row)
        if cells.count < 2 && !(leading && trailing && cells.count == 1) { return nil }
        return TableRow(blockquoteDepth: depth, cells: cells)
    }

    private static func speakableHeader(_ cells: [String]) -> String {
        let header = cells
            .map { $0.replacingOccurrences(of: "\\|", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        guard let last = header.last, !".!?:".contains(last) else { return header }
        return "\(header)."
    }

    static func summarizeMarkdownTables(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var tableLines = Set<Int>()
        var headers = [Int: String]()
        var index = 1
        while index < lines.count {
            guard let delimiter = parseRow(lines[index]),
                  let header = parseRow(lines[index - 1]),
                  delimiter.cells.allSatisfy({ matchesDelimiter($0) }),
                  header.cells.count == delimiter.cells.count,
                  header.blockquoteDepth == delimiter.blockquoteDepth
            else {
                index += 1
                continue
            }
            tableLines.insert(index - 1)
            tableLines.insert(index)
            headers[index - 1] = speakableHeader(header.cells)
            var rowIndex = index + 1
            while rowIndex < lines.count,
                  let body = parseRow(lines[rowIndex]),
                  body.blockquoteDepth == delimiter.blockquoteDepth {
                tableLines.insert(rowIndex)
                rowIndex += 1
            }
            index = rowIndex
        }
        var output = [String]()
        for (offset, line) in lines.enumerated() {
            if !tableLines.contains(offset) {
                output.append(line)
            } else if let header = headers[offset], !header.isEmpty {
                output.append(header)
            }
        }
        return output.joined(separator: "\n")
    }

    private static func matchesDelimiter(_ cell: String) -> Bool {
        delimiterCell.firstMatch(in: cell, range: NSRange(cell.startIndex..., in: cell)) != nil
    }
}
