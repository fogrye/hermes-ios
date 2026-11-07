import Foundation

extension CodeLexer {
    mutating func runMarkup() {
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
