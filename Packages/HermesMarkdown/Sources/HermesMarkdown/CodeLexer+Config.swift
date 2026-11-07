import Foundation

/// TOML and INI-style files. Both are line-oriented: keys are `.type`, `[tables]` / `[sections]` are
/// `.keyword`, values are strings, numbers and keywords.
extension CodeLexer {
    // MARK: TOML

    mutating func runTOML() {
        var stack: [UInt8] = []
        var expectKey = true
        while i < n {
            let c = b[i]
            if c == 0x0A {
                i += 1
                if stack.isEmpty { expectKey = true }
                continue
            }
            if Self.isWhitespace(c) {
                i += 1
                continue
            }
            if c == 0x23 {
                scanLineComment()
                continue
            }
            if expectKey {
                expectKey = false
                if stack.isEmpty, c == 0x5B {
                    scanTOMLTableHeader()
                    continue
                }
                if scanTOMLKey() { continue }
            }
            switch c {
            case 0x22, 0x27:
                scanString(start: i, quoteAt: i)
            case 0x5B:
                stack.append(c)
                i += 1
            case 0x7B:
                stack.append(c)
                expectKey = true
                i += 1
            case 0x5D, 0x7D:
                if !stack.isEmpty { stack.removeLast() }
                i += 1
            case 0x2C:
                if stack.last == 0x7B { expectKey = true }
                i += 1
            case 0x2B, 0x2D, 0x30...0x39:
                scanTOMLNumber()
            default:
                if Self.isLetter(c) { scanTOMLWord() } else { i += 1 }
            }
        }
    }

    /// `# …` up to (excluding) the line break and a carriage return before it.
    mutating func scanLineComment() {
        let s = i
        while i < n, b[i] != 0x0A { i += 1 }
        var e = i
        if e > s, b[e - 1] == 0x0D { e -= 1 }
        emit(.comment, s, e)
    }

    /// `[table]` / `[[array.of.tables]]` on one line (`.keyword`).
    private mutating func scanTOMLTableHeader() {
        let s = i
        let double = byte(i + 1) == 0x5B
        var j = i + (double ? 2 : 1)
        while j < n, b[j] != 0x0A, b[j] != 0x5D {
            if b[j] == 0x22 || b[j] == 0x27 {
                j = skipQuoted(at: j) ?? n
            } else {
                j += 1
            }
        }
        guard j < n, b[j] == 0x5D else {
            i += 1
            return
        }
        j += 1
        if double, byte(j) == 0x5D { j += 1 }
        emit(.keyword, s, j)
        i = j
    }

    /// Index just after the quoted run starting at `index` (single line), or `nil` when it is unterminated.
    private func skipQuoted(at index: Int) -> Int? {
        let q = b[index]
        var j = index + 1
        while j < n, b[j] != q, b[j] != 0x0A {
            if q == 0x22, b[j] == 0x5C { j += 1 }
            j += 1
        }
        return j < n && b[j] == q ? j + 1 : nil
    }

    /// A (possibly dotted or quoted) key followed by `=`. Emits the key and leaves `i` at the `=`.
    private mutating func scanTOMLKey() -> Bool {
        var j = i
        var keyEnd = i
        while j < n {
            let ch = b[j]
            if Self.isLetter(ch) || Self.isDigit(ch) || ch == 0x5F || ch == 0x2D || ch == 0x2E || ch >= 0x80 {
                j += 1
                keyEnd = j
            } else if ch == 0x20 || ch == 0x09 {
                j += 1
            } else if ch == 0x22 || ch == 0x27 {
                guard let end = skipQuoted(at: j) else { return false }
                j = end
                keyEnd = j
            } else {
                break
            }
        }
        guard j < n, b[j] == 0x3D, keyEnd > i else { return false }
        emit(.type, i, keyEnd)
        i = j
        return true
    }

    private static func isTOMLNumberByte(_ c: UInt8) -> Bool {
        isDigit(c) || isLetter(c) || c == 0x5F || c == 0x2E || c == 0x3A || c == 0x2B || c == 0x2D
    }

    /// Integers, floats, `inf`/`nan` and dates/times (`1979-05-27T07:32:00Z`, `07:32:00`) are all `.number`.
    private mutating func scanTOMLNumber() {
        let s = i
        if b[i] == 0x2B || b[i] == 0x2D { i += 1 }
        guard i < n else { return }
        if Self.isLetter(b[i]) {
            let word = i
            while i < n, Self.isLetter(b[i]) { i += 1 }
            let name = text(word, i)
            if name == "inf" || name == "nan" { emit(.number, s, i) }
            return
        }
        guard Self.isDigit(b[i]) else { return }
        while i < n, Self.isTOMLNumberByte(b[i]) { i += 1 }
        // `1979-05-27 07:32:00`: a space-separated date and time.
        if i - s == 10, b[s + 4] == 0x2D, byte(i) == 0x20, Self.isDigit(byte(i + 1)), Self.isDigit(byte(i + 2)),
           byte(i + 3) == 0x3A {
            i += 1
            while i < n, Self.isTOMLNumberByte(b[i]) { i += 1 }
        }
        emit(.number, s, i)
    }

    private mutating func scanTOMLWord() {
        let s = i
        while i < n, Self.isLetter(b[i]) || Self.isDigit(b[i]) || b[i] == 0x5F || b[i] == 0x2D { i += 1 }
        switch text(s, i) {
        case "true", "false": emit(.keyword, s, i)
        case "inf", "nan": emit(.number, s, i)
        default: break
        }
    }

    // MARK: INI

    mutating func runINI() {
        while i < n {
            while i < n, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
            guard i < n else { return }
            let c = b[i]
            if c == 0x0A || c == 0x0D {
                i += 1
                continue
            }
            let eol = lineEnd(from: i)
            if c == 0x3B || c == 0x23 {
                scanLineComment()
                continue
            }
            if c == 0x5B, let close = firstIndex(of: 0x5D, from: i, to: eol) {
                emit(.keyword, i, close + 1)
                i = close + 1
            } else if let separator = firstSeparator(from: i, to: eol) {
                var keyEnd = separator
                while keyEnd > i, b[keyEnd - 1] == 0x20 || b[keyEnd - 1] == 0x09 { keyEnd -= 1 }
                emit(.type, i, keyEnd)
                i = separator + 1
            }
            scanINIValue(until: eol)
        }
    }

    private func firstIndex(of byte: UInt8, from start: Int, to end: Int) -> Int? {
        var j = start
        while j < end {
            if b[j] == byte { return j }
            j += 1
        }
        return nil
    }

    private func firstSeparator(from start: Int, to end: Int) -> Int? {
        var j = start
        while j < end {
            if b[j] == 0x3D || b[j] == 0x3A { return j }
            j += 1
        }
        return nil
    }

    private mutating func scanINIValue(until eol: Int) {
        while i < eol {
            let c = b[i]
            if Self.isWhitespace(c) {
                i += 1
            } else if startsINIComment(at: i) {
                var e = eol
                if e > i, b[e - 1] == 0x0D { e -= 1 }
                emit(.comment, i, e)
                i = eol
            } else if c == 0x22 || c == 0x27 {
                scanString(start: i, quoteAt: i)
            } else if Self.isDigit(c) {
                scanNumber()
            } else if isIdentStart(c) {
                scanWord()
            } else {
                i += 1
            }
        }
    }

    /// `;` after whitespace, or `# ` after whitespace (`#fff` is a value, not a comment).
    private func startsINIComment(at index: Int) -> Bool {
        let c = b[index]
        guard c == 0x3B || c == 0x23, index > 0, Self.isWhitespace(b[index - 1]) else { return false }
        if c == 0x3B { return true }
        let next = byte(index + 1)
        return !(Self.isLetter(next) || Self.isDigit(next))
    }
}
