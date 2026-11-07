import Foundation

extension CodeLexer {
    mutating func runYAML() {
        var lineStart = true
        while i < n {
            let c = b[i]
            if c == 0x0A {
                i += 1
                lineStart = true
                continue
            }
            if lineStart {
                lineStart = false
                scanYAMLLineStart()
                continue
            }
            if c == 0x23, commentBoundary(at: i) {
                let s = i
                while i < n, b[i] != 0x0A { i += 1 }
                emit(.comment, s, i)
                continue
            }
            if c == 0x22 || c == 0x27 {
                scanString(start: i, quoteAt: i)
                continue
            }
            if Self.isDigit(c) {
                scanNumber()
                continue
            }
            if c == 0x26 || c == 0x2A, i + 1 < n, isIdentStart(b[i + 1]) {
                let s = i
                i += 1
                while i < n, isIdentChar(b[i]) || b[i] == 0x2D { i += 1 }
                emit(.type, s, i)
                continue
            }
            if c == 0x21 {
                let s = i
                i += 1
                while i < n, !Self.isWhitespace(b[i]) { i += 1 }
                emit(.keyword, s, i)
                continue
            }
            if isIdentStart(c) || c == 0x7E {
                scanWord()
                continue
            }
            i += 1
        }
    }

    /// Start of a YAML line: indentation, document markers (`---`/`...`), sequence markers and a mapping key.
    private mutating func scanYAMLLineStart() {
        while i < n, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
        guard i < n, b[i] != 0x0A else { return }
        if i == 0 || b[i - 1] == 0x0A, matches("---", at: i) || matches("...", at: i),
           i + 3 == n || Self.isWhitespace(b[i + 3]) {
            emit(.keyword, i, i + 3)
            i += 3
            return
        }
        // Sequence markers, possibly repeated: `- - key: value`.
        while i + 1 < n, b[i] == 0x2D, b[i + 1] == 0x20 {
            i += 2
            while i < n, b[i] == 0x20 { i += 1 }
        }
        _ = tryYAMLKey()
    }

    /// At the start of a mapping entry: `key:` (plain or quoted) → `.type` token. Returns whether
    /// anything was consumed.
    private mutating func tryYAMLKey() -> Bool {
        guard i < n else { return false }
        let s = i
        let c = b[i]
        if c == 0x22 || c == 0x27 {
            var j = i + 1
            while j < n, b[j] != c, b[j] != 0x0A {
                if c == 0x22, b[j] == 0x5C { j += 1 }
                j += 1
            }
            guard j < n, b[j] == c else { return false }
            j += 1
            var k = j
            while k < n, b[k] == 0x20 || b[k] == 0x09 { k += 1 }
            guard k < n, b[k] == 0x3A, k + 1 == n || Self.isWhitespace(b[k + 1]) else { return false }
            emit(.type, s, j)
            i = k + 1
            return true
        }
        if c == 0x23 || c == 0x5B || c == 0x7B || c == 0x7C || c == 0x3E || c == 0x26 || c == 0x2A
            || c == 0x21 || c == 0x25 || c == 0x40 || c == 0x60 {
            return false
        }
        var j = i
        while j < n, b[j] != 0x0A {
            if b[j] == 0x3A, j + 1 == n || Self.isWhitespace(b[j + 1]) {
                var e = j
                while e > s, b[e - 1] == 0x20 || b[e - 1] == 0x09 { e -= 1 }
                guard e > s else { return false }
                emit(.type, s, e)
                i = j + 1
                return true
            }
            if b[j] == 0x23, j > s, b[j - 1] == 0x20 || b[j - 1] == 0x09 { return false }
            j += 1
        }
        return false
    }
}
