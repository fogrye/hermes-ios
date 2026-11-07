import Foundation

/// Single-pass byte lexer. Tokens are contiguous byte ranges; gaps between emitted tokens are
/// emitted as `.plain`, so concatenation always reproduces the input. `emit` snaps every boundary to a
/// UTF-8 character boundary, so slicing can never split a multi-byte sequence.
///
/// The generic loop handles the C-like languages through `LanguageSpec` flags. Families with their own
/// structure (YAML, markup, TOML, INI, Dockerfile, Makefile, CSS, Markdown, diff) have their own runners
/// in the `CodeLexer+…` files; scripting languages hook into the generic loop (`CodeLexer+Languages`).
struct CodeLexer {
    let spec: LanguageSpec
    let b: [UInt8]
    var i = 0
    var covered = 0
    var tokens: [CodeToken] = []
    var pendingHeredocs: [PendingHeredoc] = []

    init(spec: LanguageSpec, bytes: [UInt8]) {
        self.spec = spec
        self.b = bytes
    }

    var n: Int { b.count }

    // MARK: Emission

    func text(_ s: Int, _ e: Int) -> String {
        String(validating: b[s..<e], as: UTF8.self) ?? ""
    }

    /// Emits `[start, end)` as `kind`, preceded by a `.plain` token for any uncovered gap. Boundaries are
    /// moved off UTF-8 continuation bytes; ranges overlapping already covered bytes are ignored.
    mutating func emit(_ kind: CodeToken.Kind, _ start: Int, _ end: Int) {
        let e0 = min(end, n)
        guard e0 > start, start >= covered else { return }
        var s = start
        var e = e0
        while s > covered, b[s] & 0xC0 == 0x80 { s -= 1 }
        while e < n, b[e] & 0xC0 == 0x80 { e += 1 }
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
        case .toml: runTOML()
        case .ini: runINI()
        case .dockerfile: runDockerfile()
        case .makefile: runMakefile()
        case .css: runCSS()
        case .markdown: runMarkdown()
        case .diff: runDiff()
        default: runGeneric()
        }
        finish()
    }

    // MARK: Byte classes

    static func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    static func isUpper(_ c: UInt8) -> Bool { c >= 0x41 && c <= 0x5A }
    static func isLower(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }
    static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    static func isWhitespace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
    static func isHex(_ c: UInt8) -> Bool {
        isDigit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66)
    }

    func isIdentStart(_ c: UInt8) -> Bool {
        Self.isLetter(c) || c == 0x5F || c >= 0x80 || (spec.dollarIdentifiers && c == 0x24)
    }

    func isIdentChar(_ c: UInt8) -> Bool {
        isIdentStart(c) || Self.isDigit(c)
            || (c == 0x2E && spec.identDots) || (c == 0x2D && spec.identDash) || (c == 0x27 && spec.identPrime)
    }

    func matches(_ pattern: [UInt8], at index: Int) -> Bool {
        guard index + pattern.count <= n else { return false }
        for k in 0..<pattern.count where b[index + k] != pattern[k] { return false }
        return true
    }

    func matches(_ pattern: StaticString, at index: Int) -> Bool {
        let count = pattern.utf8CodeUnitCount
        guard index >= 0, index + count <= n else { return false }
        let base = pattern.utf8Start
        for k in 0..<count where b[index + k] != base[k] { return false }
        return true
    }

    /// Byte at `index`, or `0` outside the input.
    func byte(_ index: Int) -> UInt8 { index >= 0 && index < n ? b[index] : 0 }

    var atLineStart: Bool { i == 0 || b[i - 1] == 0x0A }

    /// Index of the next `\n` at or after `index`, or `n`.
    func lineEnd(from index: Int) -> Int {
        var j = index
        while j < n, b[j] != 0x0A { j += 1 }
        return j
    }

    /// `#` comments in shell-like languages only start at a word boundary.
    func commentBoundary(at index: Int) -> Bool {
        guard spec.wordBoundaryComments else { return true }
        if index == 0 { return true }
        let p = b[index - 1]
        return Self.isWhitespace(p) || p == 0x3B || p == 0x28 || p == 0x7C || p == 0x26
    }

    func startsLineComment(at index: Int) -> Bool {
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
                if c == 0x0A, !pendingHeredocs.isEmpty { scanHeredocBodies() }
                continue
            }
            if scanFamilySpecific(c) { continue }
            if startsLineComment(at: i) {
                let s = i
                while i < n, b[i] != 0x0A { i += 1 }
                emit(.comment, s, i)
                continue
            }
            if let block = spec.blockComment, matches(block.open, at: i) {
                scanBlockComment(block)
                continue
            }
            if spec.shellVariables, c == 0x24 {
                scanShellVariable()
                continue
            }
            if spec.charLiterals, c == 0x27 {
                scanCharLiteral()
                continue
            }
            if spec.quotes.contains(c) {
                scanString(start: i, quoteAt: i)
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

    /// `/* … */`, nesting when the language allows it. An unterminated comment runs to the end of the input.
    mutating func scanBlockComment(_ block: (open: [UInt8], close: [UInt8])) {
        let s = i
        i += block.open.count
        var depth = 1
        while i < n {
            if spec.nestedBlockComments, matches(block.open, at: i) {
                depth += 1
                i += block.open.count
            } else if matches(block.close, at: i) {
                i += block.close.count
                depth -= 1
                if depth == 0 { break }
            } else {
                i += 1
            }
        }
        emit(.comment, s, i)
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

    /// The escape byte of strings quoted with `q`, or `nil` when backslash-style escapes do not apply.
    private func escapeByte(for q: UInt8) -> UInt8? {
        switch spec.family {
        case .sql, .ini: nil
        case .bash: q == 0x27 && !spec.singleQuoteEscapes ? nil : 0x5C
        case .yaml, .toml: q == 0x22 ? 0x5C : nil
        case .powershell: q == 0x22 ? 0x60 : nil
        default: 0x5C
        }
    }

    /// Scans a string literal whose opening quote is at `quoteAt`; `start` may precede it (prefix).
    mutating func scanString(start: Int, quoteAt: Int) {
        let q = b[quoteAt]
        i = quoteAt
        let triple = spec.tripleQuotes && (q == 0x22 || q == 0x27)
            && i + 2 < n && b[i + 1] == q && b[i + 2] == q
        let multiline = triple || spec.multilineQuotes.contains(q)
        let escape = escapeByte(for: q)
        var interpolation = spec.interpolation
        if let candidate = interpolation, !candidate.quotes.contains(q) { interpolation = nil }
        i += triple ? 3 : 1
        while i < n {
            let ch = b[i]
            if let interp = interpolation, ch == interp.marker, i + 1 < n, b[i + 1] == interp.open {
                skipInterpolation(interp, multiline: multiline)
                continue
            }
            if let escape, ch == escape {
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
                if spec.doubledQuotes, i + 1 < n, b[i + 1] == q {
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

    /// Skips a balanced `marker open … close` group starting at `i`. Without `multiline` it stops at a newline.
    mutating func skipInterpolation(_ interp: LanguageSpec.Interpolation, multiline: Bool) {
        i += 2
        var depth = 1
        while i < n {
            let c = b[i]
            if c == interp.open {
                depth += 1
            } else if c == interp.close {
                depth -= 1
                if depth == 0 {
                    i += 1
                    return
                }
            } else if c == 0x0A, !multiline {
                return
            }
            i += 1
        }
    }

    private func followedByColon(_ index: Int) -> Bool {
        var j = index
        while j < n, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
        return j < n && b[j] == 0x3A
    }

    /// `'a'` / `'\n'` are char literals, `'a` is a lifetime (Rust) or symbol (Scala): reported as `lifetimeKind`.
    private mutating func scanCharLiteral() {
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
        if let kind = spec.lifetimeKind, i + 1 < n, isIdentStart(b[i + 1]) {
            i += 1
            while i < n, isIdentChar(b[i]) { i += 1 }
            emit(kind, s, i)
            return
        }
        i += 1
    }

    /// Rust raw string starting at `s` (`r"…"`, `r#"…"#`); `i` points just after the `r`/`br` prefix.
    private mutating func scanRawString(start s: Int) -> Bool {
        var j = i
        var hashes = 0
        while j < n, b[j] == 0x23 {
            hashes += 1
            j += 1
        }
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

    /// `$name`, `${…}` and the one-character specials; PowerShell also takes `$scope:name`.
    mutating func scanShellVariable() {
        let s = i
        i += 1
        guard i < n else { return }
        let c = b[i]
        if c == 0x7B {
            while i < n, b[i] != 0x7D, b[i] != 0x0A { i += 1 }
            if i < n, b[i] == 0x7D { i += 1 }
            emit(.type, s, i)
        } else if isIdentStart(c) {
            while i < n {
                if isIdentChar(b[i]) {
                    i += 1
                } else if spec.scopedVariables, b[i] == 0x3A, i + 1 < n, isIdentStart(b[i + 1]) {
                    i += 2
                } else {
                    break
                }
            }
            var kind = CodeToken.Kind.type
            if spec.family == .powershell, ["true", "false", "null"].contains(text(s + 1, i).lowercased()) {
                kind = .keyword
            }
            emit(kind, s, i)
        } else if Self.isDigit(c) || c == 0x40 || c == 0x2A || c == 0x23 || c == 0x3F || c == 0x21 || c == 0x24 || c == 0x2D {
            i += 1
            emit(.type, s, i)
        }
    }

    // MARK: Numbers and words

    mutating func scanNumber() {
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

    mutating func scanWord() {
        let s = i
        i += 1
        while i < n, isIdentChar(b[i]) { i += 1 }
        let word = text(s, i)

        if i < n {
            if spec.family == .rust, word == "r" || word == "br", scanRawString(start: s) { return }
            if !spec.stringPrefixes.isEmpty, b[i] == 0x22 || b[i] == 0x27, spec.stringPrefixes.contains(word.lowercased()) {
                scanString(start: s, quoteAt: i)
                return
            }
            if scanFamilyWord(start: s, word: word) { return }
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
}
