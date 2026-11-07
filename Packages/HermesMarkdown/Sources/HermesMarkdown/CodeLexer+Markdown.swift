import Foundation

/// Markdown source, highlighted line by line: headings, thematic breaks, list and quote markers, fences
/// (marker `.keyword`, info string `.type`, body `.string`), inline code (`.string`), links (`[text]`
/// `.type`, `(url)` `.string`), autolinks and HTML comments.
extension CodeLexer {
    mutating func runMarkdown() {
        while i < n {
            let eol = lineEnd(from: i)
            if atLineStart, scanMarkdownBlock(eol: eol) { continue }
            scanMarkdownInline()
            if i < n, b[i] == 0x0A { i += 1 }
        }
    }

    /// End of the line's content: before the line break and a carriage return.
    private func contentEnd(of eol: Int, from start: Int) -> Int {
        eol > start && b[eol - 1] == 0x0D ? eol - 1 : eol
    }

    private func nextLine(after eol: Int) -> Int { min(n, eol + 1) }

    // MARK: Block level

    /// Handles the start of a line. Returns `true` when the whole line (or fence) was consumed; otherwise a
    /// leading list or quote marker may have been consumed and the rest is inline text.
    private mutating func scanMarkdownBlock(eol: Int) -> Bool {
        let lineStart = i
        let end = contentEnd(of: eol, from: lineStart)
        var p = lineStart
        while p < end, b[p] == 0x20, p - lineStart < 3 { p += 1 }
        guard p < end else { return false }
        let c = b[p]
        if c == 0x60 || c == 0x7E, scanMarkdownFence(marker: c, at: p, eol: eol) { return true }
        if c == 0x23, let level = headingLevel(at: p, end: end), level > 0 {
            emit(.keyword, p, end)
            i = nextLine(after: eol)
            return true
        }
        if c == 0x2D || c == 0x2A || c == 0x5F, isThematicBreak(from: p, to: end) {
            emit(.keyword, p, end)
            i = nextLine(after: eol)
            return true
        }
        if c == 0x3E {
            var q = p
            while q < end, b[q] == 0x3E || b[q] == 0x20 {
                if b[q] == 0x3E { emit(.keyword, q, q + 1) }
                q += 1
            }
            i = q
            return false
        }
        if let markerEnd = listMarkerEnd(at: p, end: end) {
            emit(.keyword, p, markerEnd)
            i = markerEnd
        }
        return false
    }

    private func headingLevel(at p: Int, end: Int) -> Int? {
        var j = p
        while j < end, b[j] == 0x23 { j += 1 }
        let level = j - p
        guard level <= 6, j == end || b[j] == 0x20 || b[j] == 0x09 else { return nil }
        return level
    }

    private func isThematicBreak(from p: Int, to end: Int) -> Bool {
        let marker = b[p]
        var count = 0
        for j in p..<end {
            if b[j] == marker {
                count += 1
            } else if b[j] != 0x20 && b[j] != 0x09 {
                return false
            }
        }
        return count >= 3
    }

    /// `- `, `* `, `+ `, `1. `, `1) ` → index after the marker.
    private func listMarkerEnd(at p: Int, end: Int) -> Int? {
        let c = b[p]
        if c == 0x2D || c == 0x2A || c == 0x2B {
            return p + 1 < end && (b[p + 1] == 0x20 || b[p + 1] == 0x09) ? p + 1 : nil
        }
        var j = p
        while j < end, Self.isDigit(b[j]), j - p < 9 { j += 1 }
        guard j > p, j < end, b[j] == 0x2E || b[j] == 0x29, j + 1 < end, b[j + 1] == 0x20 || b[j + 1] == 0x09 else {
            return nil
        }
        return j + 1
    }

    /// A fenced code block: opener, body up to the closing fence (or the end of the input), closer.
    private mutating func scanMarkdownFence(marker: UInt8, at p: Int, eol: Int) -> Bool {
        var j = p
        while j < n, b[j] == marker { j += 1 }
        let length = j - p
        let end = contentEnd(of: eol, from: p)
        guard length >= 3 else { return false }
        var infoStart = j
        while infoStart < end, b[infoStart] == 0x20 || b[infoStart] == 0x09 { infoStart += 1 }
        var infoEnd = end
        while infoEnd > infoStart, b[infoEnd - 1] == 0x20 || b[infoEnd - 1] == 0x09 { infoEnd -= 1 }
        // A backtick fence's info string cannot contain backticks (that would be inline code).
        if marker == 0x60, b[infoStart..<infoEnd].contains(0x60) { return false }
        emit(.keyword, p, j)
        emit(.type, infoStart, infoEnd)

        let bodyStart = nextLine(after: eol)
        var lineStart = bodyStart
        while lineStart < n {
            let lineEol = lineEnd(from: lineStart)
            if let closeEnd = fenceCloseEnd(marker: marker, length: length, lineStart: lineStart, eol: lineEol) {
                var bodyEnd = lineStart - 1
                if bodyEnd > bodyStart, b[bodyEnd - 1] == 0x0D { bodyEnd -= 1 }
                emit(.string, bodyStart, bodyEnd)
                emit(.keyword, closeEnd.markerStart, closeEnd.markerEnd)
                i = lineEol
                return true
            }
            lineStart = nextLine(after: lineEol)
            if lineStart == lineEol { break }
        }
        emit(.string, bodyStart, n)
        i = n
        return true
    }

    private func fenceCloseEnd(marker: UInt8, length: Int, lineStart: Int, eol: Int) -> (markerStart: Int, markerEnd: Int)? {
        var p = lineStart
        let end = contentEnd(of: eol, from: lineStart)
        while p < end, b[p] == 0x20, p - lineStart < 3 { p += 1 }
        var j = p
        while j < end, b[j] == marker { j += 1 }
        guard j - p >= length else { return nil }
        var k = j
        while k < end, b[k] == 0x20 || b[k] == 0x09 { k += 1 }
        return k == end ? (p, j) : nil
    }

    // MARK: Inline

    /// Inline spans from `i` to the end of the line (an HTML comment may continue past it).
    private mutating func scanMarkdownInline() {
        var eol = lineEnd(from: i)
        var failedTicks: UInt64 = 0
        while i < eol {
            switch b[i] {
            case 0x5C:
                i += i + 1 < eol && b[i + 1] < 0x80 ? 2 : 1
            case 0x60:
                scanInlineCode(eol: eol, failedTicks: &failedTicks)
            case 0x5B:
                scanMarkdownLink(eol: eol)
            case 0x3C:
                if scanAngle(eol: eol) { eol = lineEnd(from: i) }
            default:
                i += 1
            }
        }
    }

    /// `` `code` `` / ``` ``co`de`` ```: a closing run of exactly the same length on the line. Opening runs
    /// without a closer are remembered per length, so a line of unmatched backticks is scanned once per length.
    private mutating func scanInlineCode(eol: Int, failedTicks: inout UInt64) {
        let s = i
        var length = 0
        while s + length < eol, b[s + length] == 0x60 { length += 1 }
        if length < 64, failedTicks & (1 << UInt64(length)) != 0 {
            i += length
            return
        }
        var j = s + length
        while j < eol {
            guard b[j] == 0x60 else {
                j += 1
                continue
            }
            var run = 0
            while j + run < eol, b[j + run] == 0x60 { run += 1 }
            if run == length {
                emit(.string, s, j + run)
                i = j + run
                return
            }
            j += run
        }
        if length < 64 { failedTicks |= 1 << UInt64(length) }
        i += length
    }

    /// `[text](url)`, `[text][ref]`, and a `[ref]: url` definition at the start of a line.
    private mutating func scanMarkdownLink(eol: Int) {
        let s = i
        var j = s + 1
        while j < eol, b[j] != 0x5D, b[j] != 0x5B {
            j += b[j] == 0x5C ? 2 : 1
        }
        guard j < eol, b[j] == 0x5D else {
            i += 1
            return
        }
        let textEnd = j + 1
        let after = byte(textEnd)
        if after == 0x28 || after == 0x5B, textEnd < eol {
            let close: UInt8 = after == 0x28 ? 0x29 : 0x5D
            var k = textEnd + 1
            while k < eol, b[k] != close, b[k] != after { k += 1 }
            if k < eol, b[k] == close {
                emit(.type, s, textEnd)
                emit(.string, textEnd, k + 1)
                i = k + 1
                return
            }
        } else if after == 0x3A, s == 0 || b[s - 1] == 0x0A {
            emit(.type, s, textEnd)
            var k = textEnd + 1
            while k < eol, b[k] == 0x20 || b[k] == 0x09 { k += 1 }
            var e = k
            while e < eol, !Self.isWhitespace(b[e]) { e += 1 }
            emit(.string, k, e)
            i = e
            return
        }
        i = textEnd
    }

    /// `<!-- comment -->` (may span lines) and `<https://autolink>`. Returns whether anything was consumed.
    private mutating func scanAngle(eol: Int) -> Bool {
        if matches("<!--", at: i) {
            let s = i
            i += 4
            while i < n, !matches("-->", at: i) { i += 1 }
            i = min(n, i + 3)
            emit(.comment, s, i)
            return true
        }
        var j = i + 1
        guard j < eol, Self.isLetter(b[j]) else {
            i += 1
            return false
        }
        var isLink = false
        while j < eol, !Self.isWhitespace(b[j]), b[j] != 0x3C, b[j] != 0x3E {
            if b[j] == 0x3A || b[j] == 0x40 { isLink = true }
            j += 1
        }
        if j < eol, b[j] == 0x3E, isLink {
            emit(.string, i, j + 1)
            i = j + 1
            return true
        }
        i += 1
        return false
    }
}
