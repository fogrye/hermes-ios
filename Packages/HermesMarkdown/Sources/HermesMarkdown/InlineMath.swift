import Foundation

/// One formula found in running text: its TeX source and whether it asked for display style (`$$…$$`, `\[…\]`).
public struct MathSpan: Hashable, Sendable {
    public var source: String
    public var display: Bool

    public init(source: String, display: Bool) {
        self.source = source
        self.display = display
    }
}

public enum InlineMathSegment: Hashable, Sendable {
    case text(String)
    case math(MathSpan)
}

/// Finds LaTeX in a paragraph of prose: `$…$`, `\(…\)` (inline) and `$$…$$`, `\[…\]` (display style, set inline).
///
/// The rules are those of Pandoc/GitHub, tightened for chat output where `$` mostly means money or a shell variable:
/// - a `$` opens math only when the next character is not white space, and closes at the first following `$` that
///   does not follow white space and is not followed by a digit, a letter or `{` (`$5 and $10` is prose, and so is
///   `PATH=$HOME/bin:$PATH`, where the second `$` opens a variable);
/// - an unescaped `$` that cannot close ends the search: a formula never spans another `$`;
/// - `\$` is a literal dollar, code spans (`` `…` ``) are skipped whole;
/// - content that has no TeX marker (`\ ^ _ { } = + < >`) and reads like words (`$5 apples and 6$`) is prose;
/// - nothing is found for an unterminated opener, which lets streamed text settle into math once it is closed.
///
/// Linear in the text, working on UTF-8 bytes.
public enum InlineMath {
    /// A formula longer than this (in UTF-8 bytes) is left as text.
    public static let maxSourceBytes = 4000
    /// At most this many formulas per text are recognised (placeholders are a fixed range).
    public static let maxSpans = 256
    /// Private-use scalars standing in for formulas in `substitutingPlaceholders`.
    public static let placeholderBase: UInt32 = 0xE000

    /// Cheap pre-check: whether `text` has any opener at all.
    public static func mightContainMath(_ text: String) -> Bool {
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == 0x24 { return true }
            if previous == 0x5C, byte == 0x28 || byte == 0x5B { return true }
            previous = byte
        }
        return false
    }

    /// `text` cut into plain stretches and formulas, in order. Concatenating the plain stretches and the formulas'
    /// original delimiters reproduces `text`.
    public static func segments(in text: String) -> [InlineMathSegment] {
        guard mightContainMath(text) else { return text.isEmpty ? [] : [.text(text)] }
        let bytes = Array(text.utf8)
        var result: [InlineMathSegment] = []
        var cursor = 0
        for found in scan(bytes) {
            if found.start > cursor { result.append(.text(string(bytes, cursor, found.start))) }
            result.append(.math(found.span))
            cursor = found.end
        }
        if cursor < bytes.count { result.append(.text(string(bytes, cursor, bytes.count))) }
        return result
    }

    /// `text` with every formula replaced by one private-use scalar (`placeholder(at:)`) and the formulas in order, so
    /// the rest can go through a Markdown parser that would otherwise eat `\(`, `_` and `*` inside a formula.
    /// Text that already holds scalars of the placeholder range is returned unchanged with no spans.
    public static func substitutingPlaceholders(in text: String) -> (text: String, spans: [MathSpan]) {
        guard mightContainMath(text) else { return (text, []) }
        if text.unicodeScalars.contains(where: { spanIndex(of: $0) != nil }) { return (text, []) }
        let bytes = Array(text.utf8)
        let found = scan(bytes)
        guard !found.isEmpty else { return (text, []) }
        var out = ""
        var cursor = 0
        var spans: [MathSpan] = []
        for item in found {
            if item.start > cursor { out += string(bytes, cursor, item.start) }
            out.unicodeScalars.append(placeholder(at: spans.count))
            spans.append(item.span)
            cursor = item.end
        }
        if cursor < bytes.count { out += string(bytes, cursor, bytes.count) }
        return (out, spans)
    }

    public static func placeholder(at index: Int) -> Unicode.Scalar {
        Unicode.Scalar(placeholderBase + UInt32(index)) ?? "\u{E000}"
    }

    /// The formula index a placeholder scalar stands for, `nil` for any other scalar.
    public static func spanIndex(of scalar: Unicode.Scalar) -> Int? {
        let value = scalar.value
        guard value >= placeholderBase, value < placeholderBase + UInt32(maxSpans) else { return nil }
        return Int(value - placeholderBase)
    }

    // MARK: Scanner

    struct Found {
        var start: Int
        var end: Int
        var span: MathSpan
    }

    private static func string(_ bytes: [UInt8], _ from: Int, _ to: Int) -> String {
        String(bytes: bytes[from..<to], encoding: .utf8) ?? ""
    }

    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }
    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    /// What a closing `$` may not be followed by: a digit (a price), an ASCII letter or `{` (a shell variable).
    private static func startsWord(_ b: UInt8) -> Bool {
        isDigit(b) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x7B
    }

    static func scan(_ b: [UInt8]) -> [Found] {
        var found: [Found] = []
        let n = b.count
        var i = 0
        while i < n, found.count < maxSpans {
            switch b[i] {
            case 0x60:
                var j = i
                while j < n, b[j] == 0x60 { j += 1 }
                i = closingBackticks(b, from: j, length: j - i) ?? j
            case 0x5C:
                guard i + 1 < n else { i += 1; continue }
                let next = b[i + 1]
                if next == 0x28 || next == 0x5B,
                   let item = delimited(b, open: i, closer: next == 0x28 ? 0x29 : 0x5D, display: next == 0x5B) {
                    found.append(item)
                    i = item.end
                } else {
                    i += 2
                }
            case 0x24:
                if i + 1 < n, b[i + 1] == 0x24 {
                    if let item = doubleDollar(b, open: i) {
                        found.append(item)
                        i = item.end
                    } else {
                        i += 2
                    }
                } else if let item = singleDollar(b, open: i) {
                    found.append(item)
                    i = item.end
                } else {
                    i += 1
                }
            default:
                i += 1
            }
        }
        return found
    }

    /// The index just after the next run of exactly `length` backticks at or after `from`.
    private static func closingBackticks(_ b: [UInt8], from: Int, length: Int) -> Int? {
        var i = from
        while i < b.count {
            if b[i] == 0x60 {
                var j = i
                while j < b.count, b[j] == 0x60 { j += 1 }
                if j - i == length { return j }
                i = j
            } else {
                i += 1
            }
        }
        return nil
    }

    /// `\( … \)` / `\[ … \]` starting at `open` (the backslash).
    private static func delimited(_ b: [UInt8], open: Int, closer: UInt8, display: Bool) -> Found? {
        var j = open + 2
        let limit = min(b.count, open + 2 + maxSourceBytes)
        while j + 1 < b.count, j < limit {
            if b[j] == 0x5C {
                if b[j + 1] == closer {
                    return make(b, open: open, contentStart: open + 2, contentEnd: j, end: j + 2, display: display)
                }
                j += 2
            } else {
                j += 1
            }
        }
        return nil
    }

    /// `$$ … $$` starting at `open`.
    private static func doubleDollar(_ b: [UInt8], open: Int) -> Found? {
        var j = open + 2
        let limit = min(b.count, open + 2 + maxSourceBytes)
        while j + 1 < b.count, j < limit {
            if b[j] == 0x5C {
                j += 2
            } else if b[j] == 0x24, b[j + 1] == 0x24 {
                return make(b, open: open, contentStart: open + 2, contentEnd: j, end: j + 2, display: true)
            } else {
                j += 1
            }
        }
        return nil
    }

    /// `$ … $` starting at `open`, under the rules in the type comment.
    private static func singleDollar(_ b: [UInt8], open: Int) -> Found? {
        let n = b.count
        guard open + 1 < n, !isSpace(b[open + 1]) else { return nil }
        let limit = min(n, open + 1 + maxSourceBytes)
        var j = open + 1
        while j < limit {
            let c = b[j]
            if c == 0x5C {
                j += 2
                continue
            }
            if c == 0x0A, j + 1 < n, b[j + 1] == 0x0A { return nil }
            if c == 0x24 {
                guard j > open + 1, !isSpace(b[j - 1]), j + 1 >= n || !startsWord(b[j + 1]) else { return nil }
                return make(b, open: open, contentStart: open + 1, contentEnd: j, end: j + 1, display: false)
            }
            j += 1
        }
        return nil
    }

    private static func make(
        _ b: [UInt8], open: Int, contentStart: Int, contentEnd: Int, end: Int, display: Bool
    ) -> Found? {
        var s = contentStart
        var e = contentEnd
        while s < e, isSpace(b[s]) { s += 1 }
        while e > s, isSpace(b[e - 1]) { e -= 1 }
        guard e > s, e - s <= maxSourceBytes, !readsAsProse(b, s, e) else { return nil }
        return Found(start: open, end: end, span: MathSpan(source: string(b, s, e), display: display))
    }

    /// Words, no TeX: `5 apples and 6` between two dollar signs is a price list, not a formula.
    private static func readsAsProse(_ b: [UInt8], _ s: Int, _ e: Int) -> Bool {
        var hasWordOfThree = false
        var run = 0
        var words = 0
        var inWord = false
        for k in s..<e {
            let c = b[k]
            switch c {
            case 0x5C, 0x5E, 0x5F, 0x7B, 0x7D, 0x3D, 0x2B, 0x3C, 0x3E: return false
            default: break
            }
            if isSpace(c) {
                inWord = false
                run = 0
                continue
            }
            if !inWord {
                words += 1
                inWord = true
            }
            let isLetter = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
            run = isLetter ? run + 1 : 0
            if run >= 3 { hasWordOfThree = true }
        }
        return words >= 2 && hasWordOfThree
    }
}
