import Foundation

/// CSS, SCSS, Sass (indented) and Less.
///
/// Statements are classified when they start: a statement whose first top-level terminator is `{` is a
/// selector (`.keyword`), anything else is a declaration (property `.type`, value tokens) or an at-rule
/// (`@name` is `.keyword`, the rest is lexed like a value). The look-ahead skips exactly what the main loop
/// consumes (comments, strings, `#{…}`, parentheses, `url(…)`), so every byte is scanned a bounded number of
/// times.
extension CodeLexer {
    private enum CSSMode { case start, selector, value }

    mutating func runCSS() {
        var mode = CSSMode.start
        var depth = 0
        while i < n {
            let c = b[i]
            if Self.isWhitespace(c) {
                if c == 0x0A, spec.cssDialect == .sass, depth == 0 { mode = .start }
                i += 1
                continue
            }
            if scanCSSComment() { continue }
            if mode == .start {
                if c == 0x7D || c == 0x3B || c == 0x7B {
                    i += 1
                    continue
                }
                mode = startCSSStatement()
                continue
            }
            if c == 0x28 || c == 0x29 {
                depth = c == 0x28 ? depth + 1 : max(0, depth - 1)
                i += 1
            } else if depth == 0, c == 0x7B || c == 0x7D || c == 0x3B {
                mode = .start
                i += 1
            } else if c == 0x22 || c == 0x27 {
                scanString(start: i, quoteAt: i)
            } else if mode == .selector {
                scanCSSSelectorToken()
            } else {
                scanCSSValueToken(parenDepth: depth)
            }
        }
    }

    // MARK: Comments

    private mutating func scanCSSComment() -> Bool {
        if matches("/*", at: i), let block = spec.blockComment {
            scanBlockComment(block)
            return true
        }
        if isCSSLineComment(at: i) {
            let s = i
            while i < n, b[i] != 0x0A { i += 1 }
            emit(.comment, s, i)
            return true
        }
        return false
    }

    /// `//` comments exist in SCSS, Sass and Less only; `http://` is not one.
    private func isCSSLineComment(at index: Int) -> Bool {
        spec.cssDialect != .css && matches("//", at: index) && (index == 0 || b[index - 1] != 0x3A)
    }

    // MARK: Statements

    /// Consumes the at-rule name or the declaration's property and returns how to lex the rest.
    private mutating func startCSSStatement() -> CSSMode {
        let c = b[i]
        if c == 0x40, byte(i + 1) != 0x7B {
            if spec.cssDialect == .less, scanCSSProperty() { return .value }
            let s = i
            i += 1
            while i < n, Self.isLetter(b[i]) || b[i] == 0x2D { i += 1 }
            emit(.keyword, s, i)
            return .value
        }
        if cssStatementOpensBlock(from: i) { return .selector }
        if !scanCSSProperty(), spec.cssDialect == .less, c == 0x2E || c == 0x23 {
            // Less mixin call: `.mixin(1px; 2px);`
            var j = i + 1
            while j < n, Self.isLetter(b[j]) || Self.isDigit(b[j]) || b[j] == 0x5F || b[j] == 0x2D { j += 1 }
            emit(.keyword, i, j)
            i = j
        }
        return .value
    }

    /// `name:` (`color`, `--custom`, `$var`, `@var`, `#{$x}-suffix`): emits the name as `.type`.
    private mutating func scanCSSProperty() -> Bool {
        var j = i
        while j < n {
            let ch = b[j]
            if Self.isLetter(ch) || Self.isDigit(ch) || ch == 0x5F || ch == 0x2D || ch >= 0x80 || ch == 0x24
                || ch == 0x40 || ch == 0x2A {
                j += 1
            } else if (ch == 0x23 || ch == 0x40) && byte(j + 1) == 0x7B {
                j = skipCSSInterpolation(from: j)
            } else {
                break
            }
        }
        var k = j
        while k < n, b[k] == 0x20 || b[k] == 0x09 { k += 1 }
        guard j > i, byte(k) == 0x3A else { return false }
        emit(.type, i, j)
        i = j
        return true
    }

    // MARK: Look-ahead

    /// Whether the statement starting at `start` ends in `{` (selector, nested rule) rather than `;` / `}`.
    private func cssStatementOpensBlock(from start: Int) -> Bool {
        var j = start
        var depth = 0
        while j < n {
            switch b[j] {
            case 0x2F:
                if byte(j + 1) == 0x2A {
                    j = skipCSSBlockComment(from: j)
                    continue
                }
                if isCSSLineComment(at: j) {
                    j = lineEnd(from: j)
                    continue
                }
            case 0x22, 0x27:
                j = skipCSSString(from: j)
                continue
            case 0x23, 0x40:
                if byte(j + 1) == 0x7B {
                    j = skipCSSInterpolation(from: j)
                    continue
                }
            case 0x28:
                if let close = cssRawURLEnd(parenAt: j) {
                    j = close + 1
                    continue
                }
                depth += 1
            case 0x29:
                depth = max(0, depth - 1)
            case 0x7B:
                if depth == 0 { return true }
            case 0x7D, 0x3B:
                if depth == 0 { return false }
            case 0x0A:
                if spec.cssDialect == .sass, depth == 0 { return sassNextLineIsIndented(after: j, statementStart: start) }
            default:
                break
            }
            j += 1
        }
        return false
    }

    private func skipCSSBlockComment(from index: Int) -> Int {
        var j = index + 2
        while j < n, !matches("*/", at: j) { j += 1 }
        return min(n, j + 2)
    }

    /// Mirrors `scanString` for single-line strings with backslash escapes.
    private func skipCSSString(from index: Int) -> Int {
        let q = b[index]
        var j = index + 1
        while j < n {
            if b[j] == 0x5C {
                j = min(n, j + 2)
            } else if b[j] == q {
                return j + 1
            } else if b[j] == 0x0A {
                return j
            } else {
                j += 1
            }
        }
        return n
    }

    /// Index after the `}` closing `#{…}` / `@{…}` at `index` (stops at a newline or the end of the input).
    private func skipCSSInterpolation(from index: Int) -> Int {
        var j = index + 2
        var depth = 1
        while j < n, b[j] != 0x0A {
            if b[j] == 0x7B {
                depth += 1
            } else if b[j] == 0x7D {
                depth -= 1
                if depth == 0 { return j + 1 }
            }
            j += 1
        }
        return j
    }

    /// The `)` of an unquoted `url(…)` whose `(` is at `paren`; `nil` for any other parenthesis.
    private func cssRawURLEnd(parenAt paren: Int) -> Int? {
        guard paren >= 3, matches("url", at: paren - 3) || matches("URL", at: paren - 3),
              paren < 4 || !isIdentChar(b[paren - 4]) else { return nil }
        var j = paren + 1
        while j < n, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
        guard j < n, b[j] != 0x22, b[j] != 0x27, b[j] != 0x29 else { return nil }
        // An unquoted address has no whitespace, quotes or parentheses, so a failed scan ends at the next one.
        while j < n, b[j] != 0x29, b[j] != 0x28, b[j] != 0x22, b[j] != 0x27, !Self.isWhitespace(b[j]) { j += 1 }
        while j < n, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
        return j < n && b[j] == 0x29 ? j : nil
    }

    /// Sass: a statement is a selector when the next non-blank line is indented deeper than its own line.
    private func sassNextLineIsIndented(after newline: Int, statementStart: Int) -> Bool {
        var lineStart = statementStart
        while lineStart > 0, b[lineStart - 1] != 0x0A { lineStart -= 1 }
        var current = lineStart
        while current < n, b[current] == 0x20 || b[current] == 0x09 { current += 1 }
        let currentIndent = current - lineStart
        var next = newline + 1
        while next < n {
            var j = next
            while j < n, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
            if j >= n { return false }
            if b[j] == 0x0A || b[j] == 0x0D {
                next = j + 1
                continue
            }
            return j - next > currentIndent
        }
        return false
    }

    // MARK: Selectors

    private static func isSelectorByte(_ c: UInt8) -> Bool {
        isLetter(c) || isDigit(c) || c == 0x5F || c == 0x2D || c == 0x2E || c == 0x23 || c == 0x3A || c == 0x25
            || c == 0x26 || c == 0x2A || c == 0x5C || c >= 0x80
    }

    private mutating func scanCSSSelectorToken() {
        let c = b[i]
        if (c == 0x23 || c == 0x40) && byte(i + 1) == 0x7B {
            i = skipCSSInterpolation(from: i)
            return
        }
        if c == 0x40, spec.cssDialect == .less, Self.isLetter(byte(i + 1)) {
            scanCSSVariable(.type)
            return
        }
        guard Self.isSelectorByte(c) else {
            i += 1
            return
        }
        let s = i
        i += 1
        while i < n, Self.isSelectorByte(b[i]) {
            if b[i] == 0x23, byte(i + 1) == 0x7B { break }
            i += 1
        }
        emit(Self.isDigit(c) ? .number : .keyword, s, i)
    }

    // MARK: Values

    private mutating func scanCSSValueToken(parenDepth: Int) {
        let c = b[i]
        let next = byte(i + 1)
        switch c {
        case 0x23:
            if next == 0x7B {
                i = skipCSSInterpolation(from: i)
            } else if !scanCSSHexColor() {
                i += 1
            }
        case 0x21 where Self.isLetter(next):
            let s = i
            i += 1
            while i < n, Self.isLetter(b[i]) { i += 1 }
            emit(.keyword, s, i)
        case 0x24 where isIdentStart(next) && spec.cssDialect != .less && spec.cssDialect != .css:
            scanCSSVariable(.type)
        case 0x40 where next == 0x7B:
            i = skipCSSInterpolation(from: i)
        case 0x40 where Self.isLetter(next):
            scanCSSVariable(spec.cssDialect == .less ? .type : .keyword)
        default:
            if isCSSNumberStart(at: i) {
                scanCSSNumber()
            } else if isCSSIdentStart(at: i) {
                scanCSSIdent(parenDepth: parenDepth)
            } else {
                i += 1
            }
        }
    }

    /// `$var` / `@var` (sigil plus identifier).
    private mutating func scanCSSVariable(_ kind: CodeToken.Kind) {
        let s = i
        i += 1
        while i < n, Self.isLetter(b[i]) || Self.isDigit(b[i]) || b[i] == 0x5F || b[i] == 0x2D || b[i] >= 0x80 { i += 1 }
        emit(kind, s, i)
    }

    /// `#fff`, `#ffff`, `#ffffff`, `#ffffffff`.
    private mutating func scanCSSHexColor() -> Bool {
        var j = i + 1
        while j < n, Self.isHex(b[j]) { j += 1 }
        let digits = j - i - 1
        guard digits == 3 || digits == 4 || digits == 6 || digits == 8,
              !(j < n && (Self.isLetter(b[j]) || b[j] == 0x5F || b[j] >= 0x80)) else { return false }
        emit(.number, i, j)
        i = j
        return true
    }

    private func isCSSNumberStart(at index: Int) -> Bool {
        let c = b[index]
        if Self.isDigit(c) { return true }
        let next = byte(index + 1)
        if c == 0x2E { return Self.isDigit(next) }
        guard c == 0x2B || c == 0x2D else { return false }
        if index > 0, isIdentChar(b[index - 1]) { return false }
        return Self.isDigit(next) || (next == 0x2E && Self.isDigit(byte(index + 2)))
    }

    /// `12`, `-1.5em`, `.5`, `100%`, `1e-3`, `2x`: the number and its unit are one `.number` token.
    private mutating func scanCSSNumber() {
        let s = i
        if b[i] == 0x2B || b[i] == 0x2D { i += 1 }
        while i < n, Self.isDigit(b[i]) { i += 1 }
        if i + 1 < n, b[i] == 0x2E, Self.isDigit(b[i + 1]) {
            i += 1
            while i < n, Self.isDigit(b[i]) { i += 1 }
        }
        if i < n, b[i] == 0x65 || b[i] == 0x45 {
            let sign = (byte(i + 1) == 0x2B || byte(i + 1) == 0x2D) ? 1 : 0
            if Self.isDigit(byte(i + 1 + sign)) {
                i += 1 + sign
                while i < n, Self.isDigit(b[i]) { i += 1 }
            }
        }
        while i < n, Self.isLetter(b[i]) || b[i] == 0x25 { i += 1 }
        emit(.number, s, i)
    }

    private func isCSSIdentStart(at index: Int) -> Bool {
        let c = b[index]
        if Self.isLetter(c) || c == 0x5F || c >= 0x80 || c == 0x5C { return true }
        guard c == 0x2D else { return false }
        let next = byte(index + 1)
        return Self.isLetter(next) || next == 0x2D || next == 0x5F || next >= 0x80
    }

    private mutating func scanCSSIdent(parenDepth: Int) {
        let s = i
        i += 1
        while i < n, Self.isLetter(b[i]) || Self.isDigit(b[i]) || b[i] == 0x5F || b[i] == 0x2D || b[i] >= 0x80 || b[i] == 0x5C {
            i += b[i] == 0x5C ? 2 : 1
        }
        i = min(i, n)
        let word = text(s, i)
        if word.hasPrefix("--") {
            emit(.type, s, i)
        } else if i < n, b[i] == 0x28, let close = cssRawURLEnd(parenAt: i) {
            // url(unquoted) : the address is a string.
            var start = i + 1
            while start < close, b[start] == 0x20 || b[start] == 0x09 { start += 1 }
            emit(.string, start, close)
            i = close + 1
        } else if spec.keywords.contains(word) {
            emit(.keyword, s, i)
        } else if parenDepth > 0, isDeclarationColon(after: i) {
            // `(min-width: 600px)`, `(key: value)`
            emit(.type, s, i)
        }
    }

    private func isDeclarationColon(after index: Int) -> Bool {
        var j = index
        while j < n, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
        return byte(j) == 0x3A && byte(j + 1) != 0x3A
    }
}
