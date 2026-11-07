import Foundation

/// Language-specific scanning that hooks into the generic loop: it runs before comments, strings and
/// words, and returns whether it consumed input.
extension CodeLexer {
    mutating func scanFamilySpecific(_ c: UInt8) -> Bool {
        if c == 0x3C, let style = spec.heredoc, scanHeredocOpen(style) { return true }
        switch spec.family {
        case .ruby: return scanRuby(c)
        case .php: return scanPHP(c)
        case .lua: return scanLua(c)
        case .rLang: return scanR(c)
        case .elixir: return scanElixir(c)
        case .haskell: return scanHaskell(c)
        case .zig: return scanZig(c)
        case .nix: return scanNix(c)
        case .powershell: return scanPowerShell(c)
        default: return false
        }
    }

    /// Word-level hook (`i` is just after the word): Ruby/Elixir `key:` atoms and PowerShell cmdlets.
    mutating func scanFamilyWord(start s: Int, word: String) -> Bool {
        switch spec.family {
        case .ruby, .elixir:
            // `name: value` keyword / hash keys are atoms; `a ? b : c` and `Foo::Bar` are not.
            guard b[i] == 0x3A, i + 1 < n, Self.isWhitespace(b[i + 1]) else { return false }
            emit(.string, s, i + 1)
            i += 1
            return true
        case .powershell:
            return scanCmdlet(start: s, word: word)
        default:
            return false
        }
    }

    // MARK: Ruby

    private mutating func scanRuby(_ c: UInt8) -> Bool {
        switch c {
        case 0x3D: return scanRubyBlockComment()
        case 0x40: return scanInstanceVariable()
        case 0x3A: return scanSymbol()
        case 0x25: return scanPercentLiteral()
        default: return false
        }
    }

    /// `=begin` … `=end` at the start of a line.
    private mutating func scanRubyBlockComment() -> Bool {
        guard atLineStart, matches("=begin", at: i), i + 6 == n || Self.isWhitespace(b[i + 6]) else { return false }
        let s = i
        var lineStart = i
        var end = n
        while lineStart < n {
            let eol = lineEnd(from: lineStart)
            if lineStart > s, matches("=end", at: lineStart), lineStart + 4 == n || Self.isWhitespace(b[lineStart + 4]) {
                end = eol
                break
            }
            lineStart = eol + 1
        }
        i = end
        emit(.comment, s, end)
        return true
    }

    /// `@ivar` / `@@cvar`.
    private mutating func scanInstanceVariable() -> Bool {
        var j = i + 1
        if byte(j) == 0x40 { j += 1 }
        guard j < n, isIdentStart(b[j]) else { return false }
        while j < n, isIdentChar(b[j]) { j += 1 }
        emit(.type, i, j)
        i = j
        return true
    }

    /// `:symbol`, `:"quoted"` (Ruby, Elixir). `::` is consumed as a scope operator.
    private mutating func scanSymbol() -> Bool {
        guard i + 1 < n else { return false }
        let next = b[i + 1]
        if next == 0x3A {
            i += 2
            return true
        }
        let prev = i > 0 ? b[i - 1] : 0x20
        if isIdentChar(prev) || prev == 0x29 || prev == 0x5D { return false }
        if next == 0x22 {
            scanString(start: i, quoteAt: i + 1)
            return true
        }
        guard isIdentStart(next) else { return false }
        var j = i + 2
        while j < n, isIdentChar(b[j]) { j += 1 }
        if j < n, b[j] == 0x3F || b[j] == 0x21 { j += 1 }
        emit(.string, i, j)
        i = j
        return true
    }

    /// `%w[a b]`, `%i(a b)`, `%q{…}`, `%(…)` when the `%` cannot be the modulo operator.
    private mutating func scanPercentLiteral() -> Bool {
        let prev = i > 0 ? b[i - 1] : 0x20
        let literalContext = Self.isWhitespace(prev) || [0x28, 0x5B, 0x7B, 0x2C, 0x3D, 0x7C, 0x26].contains(prev)
        guard literalContext, i + 1 < n else { return false }
        var j = i + 1
        let hasKind = "wWiIqQrsx".utf8.contains(b[j])
        if hasKind { j += 1 }
        guard j < n else { return false }
        let open = b[j]
        let close: UInt8
        switch open {
        case 0x28: close = 0x29
        case 0x5B: close = 0x5D
        case 0x7B: close = 0x7D
        case 0x3C: close = 0x3E
        case 0x7C, 0x21, 0x2F: close = hasKind ? open : 0
        default: close = 0
        }
        guard close != 0 else { return false }
        let s = i
        j += 1
        var depth = 1
        var terminated = false
        while j < n {
            let ch = b[j]
            if ch == 0x5C {
                j = min(n, j + 2)
                continue
            }
            if open != close, ch == open {
                depth += 1
            } else if ch == close {
                depth -= 1
                if depth == 0 {
                    j += 1
                    terminated = true
                    break
                }
            }
            j += 1
        }
        if terminated, hasKind, b[s + 1] == 0x72 {
            while j < n, Self.isLetter(b[j]) { j += 1 }
        }
        i = j
        emit(.string, s, j)
        return true
    }

    // MARK: PHP

    private mutating func scanPHP(_ c: UInt8) -> Bool {
        if c == 0x3C, matches("<?", at: i) {
            let isPHP = i + 5 <= n && text(i + 2, i + 5).lowercased() == "php"
            let length = isPHP ? 5 : (byte(i + 2) == 0x3D ? 3 : 2)
            emit(.keyword, i, i + length)
            i += length
            return true
        }
        if c == 0x3F, byte(i + 1) == 0x3E {
            emit(.keyword, i, i + 2)
            i += 2
            return true
        }
        if c == 0x23, byte(i + 1) == 0x5B {
            // PHP 8 attribute: #[Name(...)]
            var j = i + 2
            while j < n, isIdentChar(b[j]) || b[j] == 0x5C { j += 1 }
            emit(.keyword, i, j)
            i = j
            return true
        }
        return false
    }

    // MARK: Lua

    private mutating func scanLua(_ c: UInt8) -> Bool {
        if c == 0x2D, byte(i + 1) == 0x2D {
            let s = i
            i += 2
            if let level = longBracketLevel(at: i) {
                skipLongBracket(level: level)
            } else {
                while i < n, b[i] != 0x0A { i += 1 }
            }
            emit(.comment, s, i)
            return true
        }
        if c == 0x5B, let level = longBracketLevel(at: i) {
            let s = i
            skipLongBracket(level: level)
            emit(.string, s, i)
            return true
        }
        return false
    }

    /// The `=` count of a long bracket opener (`[[`, `[==[`) at `index`.
    private func longBracketLevel(at index: Int) -> Int? {
        guard byte(index) == 0x5B else { return nil }
        var j = index + 1
        var level = 0
        while j < n, b[j] == 0x3D {
            level += 1
            j += 1
        }
        return byte(j) == 0x5B ? level : nil
    }

    /// Skips from the opener at `i` to just after its closing long bracket (or the end of the input).
    private mutating func skipLongBracket(level: Int) {
        i += level + 2
        while i < n {
            if b[i] == 0x5D {
                var k = 0
                while i + 1 + k < n, b[i + 1 + k] == 0x3D { k += 1 }
                if k == level, byte(i + 1 + k) == 0x5D {
                    i += k + 2
                    return
                }
            }
            i += 1
        }
    }

    // MARK: R

    private mutating func scanR(_ c: UInt8) -> Bool {
        var length = 0
        switch c {
        case 0x3C:
            if matches("<<-", at: i) { length = 3 } else if matches("<-", at: i) { length = 2 }
        case 0x2D:
            if matches("->>", at: i) { length = 3 } else if matches("->", at: i) { length = 2 }
        case 0x7C:
            if matches("|>", at: i) { length = 2 }
        case 0x25:
            // %in%, %>%, %o%, %%
            var j = i + 1
            while j < n, j < i + 24, !Self.isWhitespace(b[j]), b[j] != 0x25 { j += 1 }
            if j < n, b[j] == 0x25 { length = j + 1 - i }
        default:
            break
        }
        guard length > 0 else { return false }
        emit(.keyword, i, i + length)
        i += length
        return true
    }

    // MARK: Elixir

    private mutating func scanElixir(_ c: UInt8) -> Bool {
        switch c {
        case 0x3A: return scanSymbol()
        case 0x7E: return scanSigil()
        default: return false
        }
    }

    /// `~r/…/i`, `~w[…]a`, `~S"""…"""`.
    private mutating func scanSigil() -> Bool {
        var j = i + 1
        guard j < n else { return false }
        if Self.isLower(b[j]) {
            j += 1
        } else if Self.isUpper(b[j]) {
            while j < n, Self.isUpper(b[j]) { j += 1 }
        } else {
            return false
        }
        guard j < n else { return false }
        let open = b[j]
        let close: UInt8
        switch open {
        case 0x28: close = 0x29
        case 0x5B: close = 0x5D
        case 0x7B: close = 0x7D
        case 0x3C: close = 0x3E
        case 0x2F, 0x7C, 0x22, 0x27: close = open
        default: return false
        }
        let s = i
        let heredoc = (open == 0x22 || open == 0x27) && byte(j + 1) == open && byte(j + 2) == open
        j += heredoc ? 3 : 1
        while j < n {
            let ch = b[j]
            if ch == 0x5C {
                j = min(n, j + 2)
            } else if ch == close, !heredoc || (byte(j + 1) == close && byte(j + 2) == close) {
                j += heredoc ? 3 : 1
                break
            } else {
                j += 1
            }
        }
        while j < n, Self.isLetter(b[j]) { j += 1 }
        i = j
        emit(.string, s, j)
        return true
    }

    // MARK: Haskell

    private mutating func scanHaskell(_ c: UInt8) -> Bool {
        if c == 0x2D, byte(i + 1) == 0x2D {
            var j = i
            while j < n, b[j] == 0x2D { j += 1 }
            let symbols = "!#$%&*+./<=>?@\\^|~:".utf8
            let opensComment = !(j < n && symbols.contains(b[j])) && !(i > 0 && symbols.contains(b[i - 1]))
            if opensComment {
                let s = i
                while i < n, b[i] != 0x0A { i += 1 }
                emit(.comment, s, i)
            } else {
                i = j
            }
            return true
        }
        if c == 0x7B, matches("{-#", at: i) {
            // Pragma: {-# LANGUAGE … #-}
            let s = i
            i += 3
            while i < n, !matches("#-}", at: i) { i += 1 }
            i = min(n, i + 3)
            emit(.keyword, s, i)
            return true
        }
        return false
    }

    // MARK: Zig

    private mutating func scanZig(_ c: UInt8) -> Bool {
        guard c == 0x5C, byte(i + 1) == 0x5C else { return false }
        // Multiline string line: `\\text`.
        let s = i
        while i < n, b[i] != 0x0A { i += 1 }
        emit(.string, s, i)
        return true
    }

    // MARK: Nix

    private mutating func scanNix(_ c: UInt8) -> Bool {
        guard c == 0x27, byte(i + 1) == 0x27 else { return false }
        // Indented string: ''…'' with `'''`, `''$` and `''\x` escapes and `${…}` interpolation.
        let s = i
        i += 2
        while i < n {
            if b[i] == 0x27, byte(i + 1) == 0x27 {
                let after = byte(i + 2)
                if after == 0x27 || after == 0x24 || after == 0x5C {
                    i += after == 0x5C ? 4 : 3
                    continue
                }
                i += 2
                break
            }
            if b[i] == 0x24, byte(i + 1) == 0x7B, let interp = spec.interpolation {
                skipInterpolation(interp, multiline: true)
                continue
            }
            i += 1
        }
        i = min(i, n)
        emit(.string, s, i)
        return true
    }

    // MARK: PowerShell

    private mutating func scanPowerShell(_ c: UInt8) -> Bool {
        switch c {
        case 0x40: return scanHereString()
        case 0x2D: return scanParameter()
        case 0x5B: return scanTypeLiteral()
        default: return false
        }
    }

    /// `@"` … `"@` and `@'` … `'@`: the opener ends its line and the closer starts a line.
    private mutating func scanHereString() -> Bool {
        let q = byte(i + 1)
        guard q == 0x22 || q == 0x27 else { return false }
        var j = i + 2
        while j < n, b[j] == 0x20 || b[j] == 0x09 || b[j] == 0x0D { j += 1 }
        guard j < n, b[j] == 0x0A else { return false }
        let s = i
        var lineStart = j + 1
        var end = n
        while lineStart < n {
            if b[lineStart] == q, byte(lineStart + 1) == 0x40 {
                end = lineStart + 2
                break
            }
            lineStart = lineEnd(from: lineStart) + 1
        }
        i = end
        emit(.string, s, end)
        return true
    }

    /// `-Parameter` and `-eq`-style operators: a dash after whitespace followed by letters.
    private mutating func scanParameter() -> Bool {
        let prev = i > 0 ? b[i - 1] : 0x20
        guard Self.isWhitespace(prev) || prev == 0x28 || prev == 0x7B, Self.isLetter(byte(i + 1)) else { return false }
        var j = i + 1
        while j < n, Self.isLetter(b[j]) || Self.isDigit(b[j]) || b[j] == 0x5F { j += 1 }
        emit(.keyword, i, j)
        i = j
        return true
    }

    /// `[string]`, `[System.IO.File]`, `[int[]]`; array indexes (`$a[0]`, `$a[$i]`) are not types.
    private mutating func scanTypeLiteral() -> Bool {
        let prev = i > 0 ? b[i - 1] : 0x20
        guard !(isIdentChar(prev) || prev == 0x5D || prev == 0x29), Self.isLetter(byte(i + 1)) else { return false }
        var j = i + 1
        var depth = 1
        let limit = min(n, i + 100)
        while j < limit, depth > 0 {
            let ch = b[j]
            if ch == 0x5B {
                depth += 1
            } else if ch == 0x5D {
                depth -= 1
            } else if !(Self.isLetter(ch) || Self.isDigit(ch) || ch == 0x2E || ch == 0x5F || ch == 0x2C || ch == 0x2B) {
                return false
            }
            j += 1
        }
        guard depth == 0 else { return false }
        emit(.type, i, j)
        i = j
        return true
    }

    private static let powerShellVerbs: Set<String> = [
        "get", "set", "new", "remove", "add", "clear", "copy", "move", "test", "write", "read", "out", "invoke",
        "start", "stop", "import", "export", "select", "where", "foreach", "sort", "format", "measure", "compare",
        "convert", "convertto", "convertfrom", "join", "split", "enable", "disable", "install", "uninstall", "find",
        "update", "resolve", "push", "pop", "enter", "exit", "wait", "register", "unregister", "rename", "restart",
        "resume", "suspend", "send", "show", "hide", "lock", "unlock", "group", "save", "search", "debug", "trace",
        "grant", "revoke", "block", "unblock", "publish", "request", "confirm", "approve", "deny", "initialize",
        "mount", "dismount", "open", "close", "optimize", "repair", "reset", "restore", "backup", "edit", "expand",
        "compress", "checkpoint", "complete", "connect", "disconnect", "limit", "ping", "receive", "use", "watch",
    ]

    /// `Verb-Noun` cmdlets (`Get-ChildItem`, `get-childitem`, `ForEach-Object`) are reported as `.type`.
    private mutating func scanCmdlet(start s: Int, word: String) -> Bool {
        guard b[i] == 0x2D, Self.isLetter(byte(i + 1)) else { return false }
        let known = Self.powerShellVerbs.contains(word.lowercased()) || (Self.isUpper(b[s]) && Self.isUpper(b[i + 1]))
        guard known else { return false }
        var j = i + 1
        while j < n, Self.isLetter(b[j]) || Self.isDigit(b[j]) || b[j] == 0x5F || (b[j] == 0x2D && Self.isLetter(byte(j + 1))) {
            j += 1
        }
        emit(.type, s, j)
        i = j
        return true
    }
}
