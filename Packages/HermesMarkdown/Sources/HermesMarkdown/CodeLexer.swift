import Foundation

/// Single-pass byte lexer. Tokens are contiguous byte ranges; gaps between emitted tokens are
/// emitted as `.plain`, so concatenation always reproduces the input. Every token boundary is
/// next to an ASCII byte (or an identifier, which swallows all bytes >= 0x80), so slicing never
/// splits a UTF-8 sequence.
struct CodeLexer {
    let spec: LanguageSpec
    let b: [UInt8]
    var i = 0
    var covered = 0
    var tokens: [CodeToken] = []

    init(spec: LanguageSpec, bytes: [UInt8]) {
        self.spec = spec
        self.b = bytes
    }

    var n: Int { b.count }

    // MARK: Emission

    /// Token boundaries are ASCII bytes (see the type comment), so every slice is valid UTF-8.
    private func text(_ s: Int, _ e: Int) -> String {
        String(validating: b[s..<e], as: UTF8.self) ?? ""
    }

    private mutating func emit(_ kind: CodeToken.Kind, _ s: Int, _ e: Int) {
        guard e > s, s >= covered else { return }
        if s > covered { tokens.append(CodeToken(kind: .plain, text: text(covered, s))) }
        tokens.append(CodeToken(kind: kind, text: text(s, e)))
        covered = e
    }

    private mutating func finish() {
        if covered < n { tokens.append(CodeToken(kind: .plain, text: text(covered, n))) }
        covered = n
    }

    mutating func run() {
        switch spec.family {
        case .yaml: runYAML()
        case .markup: runMarkup()
        default: runGeneric()
        }
        finish()
    }

    // MARK: Byte classes

    private static func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    private static func isUpper(_ c: UInt8) -> Bool { c >= 0x41 && c <= 0x5A }
    private static func isLower(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }
    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    private static func isWhitespace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

    private func isIdentStart(_ c: UInt8) -> Bool {
        Self.isLetter(c) || c == 0x5F || c >= 0x80 || (spec.dollarIdentifiers && c == 0x24)
    }

    private func isIdentChar(_ c: UInt8) -> Bool {
        isIdentStart(c) || Self.isDigit(c)
    }

    private func matches(_ pattern: [UInt8], at index: Int) -> Bool {
        guard index + pattern.count <= n else { return false }
        for k in 0..<pattern.count where b[index + k] != pattern[k] { return false }
        return true
    }

    /// `#` comments in shell-like languages only start at a word boundary.
    private func commentBoundary(at index: Int) -> Bool {
        guard spec.family == .bash || spec.family == .yaml else { return true }
        if index == 0 { return true }
        let p = b[index - 1]
        return Self.isWhitespace(p) || p == 0x3B || p == 0x28 || p == 0x7C || p == 0x26
    }

    private func startsLineComment(at index: Int) -> Bool {
        for marker in spec.lineComments where matches(marker, at: index) {
            return commentBoundary(at: index)
        }
        return false
    }

    // MARK: Generic loop

    private mutating func runGeneric() {
        while i < n {
            let c = b[i]
            if Self.isWhitespace(c) {
                i += 1
                continue
            }
            if startsLineComment(at: i) {
                let s = i
                while i < n, b[i] != 0x0A { i += 1 }
                emit(.comment, s, i)
                continue
            }
            if let block = spec.blockComment, matches(block.open, at: i) {
                let s = i
                i += block.open.count
                while i < n, !matches(block.close, at: i) { i += 1 }
                i = min(n, i + block.close.count)
                emit(.comment, s, i)
                continue
            }
            if spec.family == .bash, c == 0x24 {
                scanShellVariable()
                continue
            }
            if spec.quotes.contains(c) {
                scanString(start: i, quoteAt: i)
                continue
            }
            if spec.family == .rust, c == 0x27 {
                scanRustQuote()
                continue
            }
            if Self.isDigit(c) {
                scanNumber()
                continue
            }
            if scanAtAttribute(c) { continue }
            if scanHashDirective(c) { continue }
            if isIdentStart(c) {
                scanWord()
                continue
            }
            i += 1
        }
    }

    /// `@Attribute` / `@a.b.c` in languages with at-attributes; returns whether one was consumed.
    private mutating func scanAtAttribute(_ c: UInt8) -> Bool {
        guard spec.atAttributes, c == 0x40, i + 1 < n, isIdentStart(b[i + 1]) else { return false }
        let s = i
        i += 1
        while i < n, isIdentChar(b[i]) || b[i] == 0x2E { i += 1 }
        while i > s + 1, b[i - 1] == 0x2E { i -= 1 }
        emit(.keyword, s, i)
        return true
    }

    /// `#directive` in languages with hash directives; returns whether one was consumed.
    private mutating func scanHashDirective(_ c: UInt8) -> Bool {
        guard spec.hashDirectives, c == 0x23, i + 1 < n, Self.isLetter(b[i + 1]) else { return false }
        let s = i
        i += 1
        while i < n, isIdentChar(b[i]) { i += 1 }
        emit(.keyword, s, i)
        return true
    }

    // MARK: Strings

    /// Scans a string literal whose opening quote is at `quoteAt`; `start` may precede it (prefix).
    private mutating func scanString(start: Int, quoteAt: Int) {
        let q = b[quoteAt]
        i = quoteAt
        let triple = spec.tripleQuotes && (q == 0x22 || q == 0x27)
            && i + 2 < n && b[i + 1] == q && b[i + 2] == q
        let multiline = triple || spec.multilineQuotes.contains(q)
        let escapes: Bool
        switch spec.family {
        case .sql: escapes = false
        case .bash: escapes = q != 0x27
        case .yaml: escapes = q == 0x22
        default: escapes = true
        }
        i += triple ? 3 : 1
        while i < n {
            let ch = b[i]
            if escapes, ch == 0x5C {
                i = min(n, i + 2)
                continue
            }
            if ch == q {
                if triple {
                    if i + 2 < n, b[i + 1] == q, b[i + 2] == q {
                        i += 3
                        break
                    }
                    i += 1
                    continue
                }
                if spec.family == .sql || spec.family == .yaml, i + 1 < n, b[i + 1] == q {
                    i += 2
                    continue
                }
                i += 1
                break
            }
            if ch == 0x0A, !multiline { break }
            i += 1
        }
        var kind = CodeToken.Kind.string
        if spec.family == .json, followedByColon(i) { kind = .type }
        emit(kind, start, i)
    }

    private func followedByColon(_ index: Int) -> Bool {
        var j = index
        while j < n, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
        return j < n && b[j] == 0x3A
    }

    /// Rust: `'a'` / `'\n'` are char literals, `'a` is a lifetime.
    private mutating func scanRustQuote() {
        let s = i
        if i + 2 < n, b[i + 1] == 0x5C {
            // Escaped char literal: '\n', '\'', '\u{1F600}'.
            var j = i + 3
            let limit = min(n, i + 14)
            while j < limit, b[j] != 0x27 { j += 1 }
            if j < limit {
                i = j + 1
                emit(.string, s, i)
                return
            }
            i += 1
            return
        }
        // Plain char literal: 'x' or a multi-byte scalar.
        var j = i + 1
        if j < n {
            if b[j] >= 0x80 {
                while j < n, b[j] >= 0x80, j < i + 5 { j += 1 }
            } else if b[j] != 0x27 {
                j += 1
            }
        }
        if j > i + 1, j < n, b[j] == 0x27 {
            i = j + 1
            emit(.string, s, i)
            return
        }
        if i + 1 < n, isIdentStart(b[i + 1]) {
            i += 1
            while i < n, isIdentChar(b[i]) { i += 1 }
            emit(.type, s, i)
            return
        }
        i += 1
    }

    /// Rust raw string starting at `s` (`r"…"`, `r#"…"#`); `i` points just after the `r`/`br` prefix.
    private mutating func scanRawString(start s: Int) -> Bool {
        var j = i
        var hashes = 0
        while j < n, b[j] == 0x23 { hashes += 1; j += 1 }
        guard j < n, b[j] == 0x22 else { return false }
        j += 1
        while j < n {
            if b[j] == 0x22 {
                var k = 0
                while k < hashes, j + 1 + k < n, b[j + 1 + k] == 0x23 { k += 1 }
                if k == hashes {
                    j += 1 + hashes
                    i = j
                    emit(.string, s, i)
                    return true
                }
            }
            j += 1
        }
        i = n
        emit(.string, s, i)
        return true
    }

    // MARK: Shell variables

    private mutating func scanShellVariable() {
        let s = i
        i += 1
        guard i < n else { return }
        let c = b[i]
        if c == 0x7B {
            while i < n, b[i] != 0x7D, b[i] != 0x0A { i += 1 }
            if i < n, b[i] == 0x7D { i += 1 }
            emit(.type, s, i)
        } else if isIdentStart(c) {
            while i < n, isIdentChar(b[i]) { i += 1 }
            emit(.type, s, i)
        } else if Self.isDigit(c) || c == 0x40 || c == 0x2A || c == 0x23 || c == 0x3F || c == 0x21 || c == 0x24 || c == 0x2D {
            i += 1
            emit(.type, s, i)
        }
    }

    // MARK: Numbers and words

    private mutating func scanNumber() {
        let s = i
        let hex = b[i] == 0x30 && i + 1 < n && (b[i + 1] == 0x78 || b[i + 1] == 0x58)
        while i < n {
            let ch = b[i]
            if Self.isDigit(ch) || Self.isLetter(ch) || ch == 0x5F {
                i += 1
            } else if ch == 0x2E, i + 1 < n, Self.isDigit(b[i + 1]) {
                i += 1
            } else if ch == 0x2B || ch == 0x2D, !hex, i > s, b[i - 1] == 0x65 || b[i - 1] == 0x45,
                      i + 1 < n, Self.isDigit(b[i + 1]) {
                i += 1
            } else {
                break
            }
        }
        emit(.number, s, i)
    }

    private mutating func scanWord() {
        let s = i
        i += 1
        while i < n, isIdentChar(b[i]) { i += 1 }
        let word = text(s, i)

        if i < n, spec.family == .python || spec.family == .rust {
            if spec.family == .rust, word == "r" || word == "br", scanRawString(start: s) { return }
            if spec.stringPrefixes.contains(word.lowercased()), b[i] == 0x22 || b[i] == 0x27 {
                scanString(start: s, quoteAt: i)
                return
            }
        }

        let key = spec.caseInsensitive ? word.lowercased() : word
        if spec.keywords.contains(key) {
            emit(.keyword, s, i)
        } else if spec.types.contains(key) {
            emit(.type, s, i)
        } else if spec.capitalizedTypes, Self.isUpper(b[s]), hasLowercase(s, i) {
            emit(.type, s, i)
        }
    }

    private func hasLowercase(_ s: Int, _ e: Int) -> Bool {
        for k in s..<e where Self.isLower(b[k]) { return true }
        return false
    }

    // MARK: YAML

    private mutating func runYAML() {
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
        if i == 0 || b[i - 1] == 0x0A, matches(Array("---".utf8), at: i) || matches(Array("...".utf8), at: i),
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

    // MARK: Markup (HTML / XML)

    private mutating func runMarkup() {
        let commentOpen = Array("<!--".utf8)
        let commentClose = Array("-->".utf8)
        while i < n {
            guard b[i] == 0x3C else {
                i += 1
                continue
            }
            if matches(commentOpen, at: i) {
                let s = i
                i += commentOpen.count
                while i < n, !matches(commentClose, at: i) { i += 1 }
                i = min(n, i + commentClose.count)
                emit(.comment, s, i)
                continue
            }
            guard i + 1 < n, Self.isLetter(b[i + 1]) || b[i + 1] == 0x2F || b[i + 1] == 0x21 || b[i + 1] == 0x3F else {
                i += 1
                continue
            }
            scanTag()
        }
    }

    private mutating func scanTag() {
        let s = i
        i += 1
        if i < n, b[i] == 0x2F || b[i] == 0x21 || b[i] == 0x3F { i += 1 }
        while i < n, isIdentChar(b[i]) || b[i] == 0x3A || b[i] == 0x2E || b[i] == 0x2D { i += 1 }
        emit(.keyword, s, i)
        while i < n {
            let c = b[i]
            if Self.isWhitespace(c) || c == 0x3D {
                i += 1
            } else if c == 0x3E {
                emit(.keyword, i, i + 1)
                i += 1
                return
            } else if c == 0x2F || c == 0x3F, i + 1 < n, b[i + 1] == 0x3E {
                emit(.keyword, i, i + 2)
                i += 2
                return
            } else if c == 0x22 || c == 0x27 {
                let q = c
                let start = i
                i += 1
                // An attribute value ends at its closing quote; an unterminated one stops at the
                // end of the tag or line instead of swallowing the rest of the document.
                while i < n, b[i] != q, b[i] != 0x3E, b[i] != 0x0A { i += 1 }
                if i < n, b[i] == q { i += 1 }
                emit(.string, start, i)
            } else if c == 0x3C {
                // Unterminated tag; let the caller restart at the new `<`.
                return
            } else {
                let start = i
                while i < n, !Self.isWhitespace(b[i]), b[i] != 0x3D, b[i] != 0x3E, b[i] != 0x2F, b[i] != 0x22,
                      b[i] != 0x27, b[i] != 0x3C { i += 1 }
                if i == start { i += 1 } else { emit(.type, start, i) }
            }
        }
    }
}
