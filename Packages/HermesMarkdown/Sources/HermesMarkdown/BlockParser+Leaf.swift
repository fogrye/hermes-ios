import Foundation

// Leaf blocks: ATX/setext headings, thematic breaks, fenced code and `$$` math.
extension BlockParser {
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

    /// Consumes a fenced code block whose opening line is `lines[start]`. An unterminated fence runs to the end.
    static func parseFence(lines: [Line], start: Int, fence: Fence) -> (block: MarkdownBlock, next: Int) {
        var content: [String] = []
        var j = start + 1
        while j < lines.count {
            if isClosingFence(lines[j], fence) {
                j += 1
                break
            }
            content.append(Bytes.string(Bytes.strip(lines[j], columns: fence.indent)))
            j += 1
        }
        return (.codeBlock(language: fence.language, code: content.joined(separator: "\n")), j)
    }

    /// Consumes an indented code block starting at `lines[start]`; trailing blank lines are not part of it.
    static func parseIndentedCode(lines: [Line], start: Int) -> (block: MarkdownBlock, next: Int) {
        var j = start
        var end = start
        while j < lines.count {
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
        for k in start..<end {
            if k > start { code += "\n" }
            code += Bytes.string(Bytes.strip(lines[k], columns: 4))
        }
        return (.codeBlock(language: nil, code: code), end)
    }

    // MARK: Math

    /// The two spellings of display math: `$$ … $$` and `\[ … \]`. Both become `.codeBlock(language: "math")`.
    enum MathDelimiter {
        case dollars, brackets

        var openingSecond: UInt8 { self == .dollars ? Bytes.dollar : Bytes.leftBracket }
        var closingSecond: UInt8 { self == .dollars ? Bytes.dollar : Bytes.rightBracket }
        var closingFirst: UInt8 { self == .dollars ? Bytes.dollar : Bytes.backslash }

        /// Whether `line` (already trimmed) ends with the closing delimiter.
        func isClosing(_ line: Line) -> Bool {
            line.count >= 2 && line[line.endIndex - 1] == closingSecond && line[line.endIndex - 2] == closingFirst
        }
    }

    enum MathOpening {
        case single(String)
        /// `first` is the content that follows the opener on its own line (`\[ x = 1`), when there is any.
        case multiline(indent: Int, first: String?)
    }

    static func mathOpening(_ line: Line) -> (opening: MathOpening, delimiter: MathDelimiter)? {
        let (columns, index) = Bytes.indent(line)
        guard columns < 4, index + 1 < line.endIndex else { return nil }
        let delimiter: MathDelimiter
        if line[index] == Bytes.dollar, line[index + 1] == Bytes.dollar {
            delimiter = .dollars
        } else if line[index] == Bytes.backslash, line[index + 1] == Bytes.leftBracket {
            delimiter = .brackets
        } else {
            return nil
        }
        let rest = Bytes.trimmed(line[(index + 2)...])
        if rest.isEmpty { return (.multiline(indent: columns, first: nil), delimiter) }
        if delimiter.isClosing(rest) {
            let content = Bytes.trimmed(rest[rest.startIndex..<(rest.endIndex - 2)])
            return (.single(Bytes.string(content)), delimiter)
        }
        // `$$5 and more` is prose; a line that opens `\[` is math even when it closes on a later line.
        guard delimiter == .brackets else { return nil }
        return (.multiline(indent: columns, first: Bytes.string(rest)), delimiter)
    }

    static func parseMath(lines: [Line], start: Int) -> (block: MarkdownBlock, next: Int)? {
        guard let (opening, delimiter) = mathOpening(lines[start]) else { return nil }
        switch opening {
        case .single(let content):
            return (.codeBlock(language: "math", code: content), start + 1)
        case .multiline(let indent, let first):
            var content: [String] = []
            if let first { content.append(first) }
            var j = start + 1
            while j < lines.count {
                let l = lines[j]
                let t = Bytes.trimmed(l)
                if delimiter.isClosing(t) {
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
}
