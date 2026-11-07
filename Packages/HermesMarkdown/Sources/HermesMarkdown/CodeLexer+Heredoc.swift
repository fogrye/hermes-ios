import Foundation

/// A here-document whose body starts after the current line.
struct PendingHeredoc {
    var id: [UInt8]
    /// The terminator may be indented (`<<-`, `<<~`, PHP 7.3+).
    var indentable: Bool
    var style: LanguageSpec.HeredocStyle
}

extension CodeLexer {
    /// At `<`: recognises `<<ID`, `<<-ID`, `<<'ID'` (shell), `<<~ID` / `<<-ID` / `<<ID` (Ruby) and `<<<ID`
    /// (PHP). The marker is emitted as a string and the body is scanned when the line ends.
    mutating func scanHeredocOpen(_ style: LanguageSpec.HeredocStyle) -> Bool {
        let s = i
        var j = i
        var indentable = false
        var spaced = false
        switch style {
        case .php:
            guard matches("<<<", at: j) else { return false }
            j += 3
            indentable = true
            while j < n, b[j] == 0x20 || b[j] == 0x09 { j += 1 }
        case .shell:
            guard matches("<<", at: j) else { return false }
            if byte(j + 2) == 0x3C {
                // Here-string `<<<`: not a here-document.
                i += 3
                return true
            }
            j += 2
            if byte(j) == 0x2D {
                indentable = true
                j += 1
            }
            while j < n, b[j] == 0x20 || b[j] == 0x09 {
                spaced = true
                j += 1
            }
        case .ruby:
            guard matches("<<", at: j) else { return false }
            j += 2
            if byte(j) == 0x7E || byte(j) == 0x2D {
                indentable = true
                j += 1
            }
        }
        guard let (id, end, quoted) = heredocIdentifier(at: j, style: style) else { return false }
        // `a << b` and `1 << n` are shifts: unquoted ids must look like a delimiter.
        if !quoted, !indentable || style == .shell {
            let first = id[0]
            let delimiterLike = Self.isUpper(first) || first == 0x5F
            if style == .ruby, !indentable, !delimiterLike { return false }
            if style == .shell, spaced, !delimiterLike { return false }
        }
        pendingHeredocs.append(PendingHeredoc(id: id, indentable: indentable, style: style))
        i = end
        emit(.string, s, end)
        return true
    }

    /// The delimiter word of a here-document: quoted (`'EOF'`, `"EOF"`, shell `\EOF`) or bare.
    private func heredocIdentifier(at start: Int, style: LanguageSpec.HeredocStyle) -> (id: [UInt8], end: Int, quoted: Bool)? {
        guard start < n else { return nil }
        let c = b[start]
        if c == 0x27 || c == 0x22 || c == 0x60 {
            var j = start + 1
            while j < n, b[j] != c, b[j] != 0x0A { j += 1 }
            guard j < n, b[j] == c, j > start + 1 else { return nil }
            return (Array(b[(start + 1)..<j]), j + 1, true)
        }
        var j = start
        var quoted = false
        if style == .shell, c == 0x5C {
            quoted = true
            j += 1
        }
        guard j < n, Self.isLetter(b[j]) || b[j] == 0x5F else { return nil }
        let wordStart = j
        while j < n, Self.isLetter(b[j]) || Self.isDigit(b[j]) || b[j] == 0x5F { j += 1 }
        return (Array(b[wordStart..<j]), j, quoted)
    }

    /// `i` is at the first byte after the newline that ends a line with pending here-documents.
    mutating func scanHeredocBodies() {
        let pending = pendingHeredocs
        pendingHeredocs.removeAll()
        for heredoc in pending {
            let s = i
            var lineStart = i
            var end = n
            while lineStart < n {
                let eol = lineEnd(from: lineStart)
                if let terminatorEnd = heredocTerminatorEnd(heredoc, lineStart: lineStart, lineEnd: eol) {
                    end = terminatorEnd
                    break
                }
                lineStart = eol + 1
            }
            i = end
            emit(.string, s, end)
        }
    }

    /// End of the terminator on the line `[lineStart, lineEnd)`, or `nil` when the line is not the terminator.
    private func heredocTerminatorEnd(_ heredoc: PendingHeredoc, lineStart: Int, lineEnd eol: Int) -> Int? {
        var start = lineStart
        var end = eol
        if end > start, b[end - 1] == 0x0D { end -= 1 }
        if heredoc.indentable {
            while start < end, b[start] == 0x20 || b[start] == 0x09 { start += 1 }
        }
        let id = heredoc.id
        guard end - start >= id.count else { return nil }
        for k in 0..<id.count where b[start + k] != id[k] { return nil }
        if heredoc.style == .php {
            // PHP allows `EOT;` / `EOT)`: the id ends at a non-identifier byte.
            let next = start + id.count
            if next < end, Self.isLetter(b[next]) || Self.isDigit(b[next]) || b[next] == 0x5F { return nil }
            return next
        }
        return end - start == id.count ? end : nil
    }
}
