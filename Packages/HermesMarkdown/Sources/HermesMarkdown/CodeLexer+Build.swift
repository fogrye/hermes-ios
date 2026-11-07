import Foundation

/// Dockerfile and Makefile. Both are line-oriented with `\` continuations.
extension CodeLexer {
    /// Whether the line that ends at `index` (a `\n` or the end of the input) ends with a backslash.
    private func endsWithBackslash(before index: Int) -> Bool {
        var j = index - 1
        while j >= 0, b[j] == 0x0D || b[j] == 0x20 || b[j] == 0x09 { j -= 1 }
        return j >= 0 && b[j] == 0x5C
    }

    // MARK: Dockerfile

    private struct DockerLine {
        var isFrom = false
        var hasAssignments = false
        var afterAs = false
    }

    mutating func runDockerfile() {
        var continuation = false
        while i < n {
            while i < n, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
            guard i < n else { return }
            let c = b[i]
            if c == 0x0A {
                i += 1
                continue
            }
            if c == 0x23 {
                scanLineComment()
                continue
            }
            var line = DockerLine()
            if !continuation { line = scanDockerInstruction() }
            scanDockerLine(&line)
            continuation = endsWithBackslash(before: i)
        }
    }

    /// The instruction keyword at the start of a (non-continuation) line; `ONBUILD` takes a second one.
    private mutating func scanDockerInstruction() -> DockerLine {
        var line = DockerLine()
        for _ in 0..<2 {
            let s = i
            var j = i
            while j < n, Self.isLetter(b[j]) { j += 1 }
            let word = text(s, j).lowercased()
            guard j > s, spec.keywords.contains(word) else { break }
            emit(.keyword, s, j)
            i = j
            switch word {
            case "from": line.isFrom = true
            case "env", "arg", "label": line.hasAssignments = true
            default: break
            }
            guard word == "onbuild" else { break }
            while i < n, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
        }
        return line
    }

    /// The rest of an instruction line, up to (excluding) its newline; strings may run past it.
    private mutating func scanDockerLine(_ line: inout DockerLine) {
        while i < n, b[i] != 0x0A {
            let c = b[i]
            if Self.isWhitespace(c) {
                i += 1
            } else if c == 0x23, i > 0, Self.isWhitespace(b[i - 1]) {
                scanLineComment()
            } else if c == 0x22 || c == 0x27 {
                scanString(start: i, quoteAt: i)
            } else if c == 0x24 {
                scanShellVariable()
            } else if Self.isDigit(c) {
                scanNumber()
            } else if isIdentStart(c) {
                scanDockerWord(&line)
            } else {
                i += 1
            }
        }
    }

    private mutating func scanDockerWord(_ line: inout DockerLine) {
        let s = i
        i += 1
        while i < n, isIdentChar(b[i]) { i += 1 }
        if line.afterAs {
            line.afterAs = false
            emit(.type, s, i)
        } else if line.isFrom, text(s, i).lowercased() == "as" {
            line.afterAs = true
            emit(.keyword, s, i)
        } else if line.hasAssignments, byte(i) == 0x3D {
            emit(.type, s, i)
        }
    }

    // MARK: Makefile

    private enum MakeLineKind {
        case assignment(lhsEnd: Int, operatorEnd: Int)
        case rule(colon: Int)
        case other
    }

    mutating func runMakefile() {
        var continuation = false
        var recipe = false
        while i < n {
            let c = b[i]
            if c == 0x0A {
                i += 1
                continue
            }
            if !continuation {
                recipe = c == 0x09
                if !recipe { scanMakeStatement() }
            }
            scanMakeTokens(recipe: recipe)
            continuation = endsWithBackslash(before: i)
        }
    }

    /// Start of a non-recipe line: directive, assignment (`NAME := …`), rule (`targets: prerequisites`).
    private mutating func scanMakeStatement(depth: Int = 0) {
        while i < n, b[i] == 0x20 { i += 1 }
        guard i < n, b[i] != 0x0A, b[i] != 0x23 else { return }
        if let directive = scanMakeDirective() {
            switch directive {
            case "else", "override", "private":
                // `else ifeq …`, `override define X`, `override CFLAGS += -g`
                if depth < 2 { scanMakeStatement(depth: depth + 1) }
            case "define", "undefine", "ifdef", "ifndef", "export", "unexport":
                emitDirectiveName()
            default:
                break
            }
            return
        }
        switch classifyMakeLine() {
        case let .assignment(lhsEnd, operatorEnd):
            var e = lhsEnd
            while e > i, b[e - 1] == 0x20 || b[e - 1] == 0x09 { e -= 1 }
            emit(.type, i, e)
            i = operatorEnd
        case let .rule(colon):
            emitMakeTargets(until: colon)
            i = colon
        case .other:
            break
        }
    }

    /// `include`, `ifeq`, `define`, … at the start of a line; returns the directive that was consumed.
    private mutating func scanMakeDirective() -> String? {
        let s = i
        var j = i
        while j < n, Self.isLetter(b[j]) || b[j] == 0x2D || b[j] == 0x5F { j += 1 }
        let word = text(s, j)
        guard j > s, spec.keywords.contains(word) else { return nil }
        let next = byte(j)
        guard j == n || next == 0x20 || next == 0x09 || next == 0x0A || next == 0x0D || next == 0x28 else { return nil }
        emit(.keyword, s, j)
        i = j
        return word
    }

    /// The variable or conditional name after `define`, `ifdef`, `export`, …
    private mutating func emitDirectiveName() {
        while i < n, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
        var e = i
        while e < n, Self.isLetter(b[e]) || Self.isDigit(b[e]) || b[e] == 0x5F || b[e] == 0x2E || b[e] == 0x2D { e += 1 }
        emit(.type, i, e)
        i = e
    }

    /// Finds the first top-level `:` (rule) or assignment operator on the line starting at `i`.
    private func classifyMakeLine() -> MakeLineKind {
        var j = i
        while j < n, b[j] != 0x0A {
            let ch = b[j]
            if ch == 0x23 { break }
            if ch == 0x24, byte(j + 1) == 0x28 || byte(j + 1) == 0x7B {
                j = skipMakeReference(from: j)
                continue
            }
            if ch == 0x5C {
                j += 2
                continue
            }
            if ch == 0x3D {
                var k = j
                while k > i, b[k - 1] == 0x3A || b[k - 1] == 0x3F || b[k - 1] == 0x2B || b[k - 1] == 0x21 { k -= 1 }
                return .assignment(lhsEnd: k, operatorEnd: j + 1)
            }
            if ch == 0x3A {
                var k = j
                while k < n, b[k] == 0x3A { k += 1 }
                if k < n, b[k] == 0x3D { return .assignment(lhsEnd: j, operatorEnd: k + 1) }
                return .rule(colon: j)
            }
            j += 1
        }
        return .other
    }

    /// Index just after a `$(…)` / `${…}` reference starting at `index`; a missing closer (or a reference
    /// longer than a screenful) ends the skip after the opener.
    private func skipMakeReference(from index: Int) -> Int {
        let open = b[index + 1]
        let close: UInt8 = open == 0x28 ? 0x29 : 0x7D
        var depth = 1
        var j = index + 2
        let limit = min(n, index + 512)
        while j < limit, b[j] != 0x0A {
            if b[j] == open {
                depth += 1
            } else if b[j] == close {
                depth -= 1
                if depth == 0 { return j + 1 }
            }
            j += 1
        }
        return index + 2
    }

    /// Target words before the colon: `.type`; special targets (`.PHONY`) are `.keyword`.
    private mutating func emitMakeTargets(until colon: Int) {
        var j = i
        while j < colon {
            while j < colon, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
            let s = j
            while j < colon, b[j] != 0x20, b[j] != 0x09 {
                if b[j] == 0x24, byte(j + 1) == 0x28 || byte(j + 1) == 0x7B {
                    j = min(colon, skipMakeReference(from: j))
                } else {
                    j += 1
                }
            }
            guard j > s else { continue }
            let special = b[s] == 0x2E && j - s > 1 && Self.isUpper(b[s + 1])
            emit(special ? .keyword : .type, s, j)
        }
    }

    /// Variables, strings and comments up to (excluding) the newline.
    private mutating func scanMakeTokens(recipe: Bool) {
        while i < n, b[i] != 0x0A {
            let c = b[i]
            if c == 0x23 {
                let prev = i > 0 ? b[i - 1] : 0x20
                let isComment = recipe ? Self.isWhitespace(prev) : prev != 0x5C
                if isComment {
                    scanLineComment()
                } else {
                    i += 1
                }
            } else if c == 0x24 {
                scanMakeVariable()
            } else if c == 0x22 || c == 0x27 {
                scanString(start: i, quoteAt: i)
            } else if c == 0x5C {
                i += 1
                if i < n, b[i] != 0x0A, b[i] != 0x0D { i += 1 }
            } else {
                i += 1
            }
        }
    }

    /// `$(VAR)`, `${VAR}`, `$(shell …)` (function name as keyword), `$@ $< $^`, `$$shellvar`.
    private mutating func scanMakeVariable() {
        let s = i
        let next = byte(i + 1)
        if next == 0x24 {
            var j = i + 2
            if byte(j) == 0x7B {
                while j < n, j < i + 64, b[j] != 0x7D, b[j] != 0x0A { j += 1 }
                if byte(j) == 0x7D { j += 1 }
            } else if j < n, isIdentStart(b[j]) {
                while j < n, isIdentChar(b[j]) { j += 1 }
            }
            emit(.type, s, j)
            i = j
        } else if next == 0x28 || next == 0x7B {
            var j = i + 2
            while j < n, Self.isLetter(b[j]) || Self.isDigit(b[j]) || b[j] == 0x5F || b[j] == 0x2D || b[j] == 0x2E { j += 1 }
            if j > i + 2, byte(j) == 0x20 || byte(j) == 0x09, spec.types.contains(text(i + 2, j)) {
                emit(.keyword, s, j)
                i = j
                return
            }
            let end = skipMakeReference(from: i)
            emit(.type, s, end)
            i = end
        } else if next != 0, next < 0x80, !Self.isWhitespace(next), next != 0x23 {
            emit(.type, s, i + 2)
            i += 2
        } else {
            i += 1
        }
    }
}
