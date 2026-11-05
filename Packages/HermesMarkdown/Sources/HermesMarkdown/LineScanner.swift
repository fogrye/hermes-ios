import Foundation

/// A source line as a slice of the UTF-8 bytes of the whole document. Slicing never copies.
typealias Line = ArraySlice<UInt8>

/// Byte-level helpers shared by the block parser. Everything here is linear in the line length.
enum Bytes {
    static let space: UInt8 = 0x20
    static let tab: UInt8 = 0x09
    static let newline: UInt8 = 0x0A
    static let carriageReturn: UInt8 = 0x0D
    static let backslash: UInt8 = 0x5C
    static let pipe: UInt8 = 0x7C
    static let hash: UInt8 = 0x23
    static let backtick: UInt8 = 0x60
    static let tilde: UInt8 = 0x7E
    static let greaterThan: UInt8 = 0x3E
    static let dollar: UInt8 = 0x24
    static let dash: UInt8 = 0x2D
    static let plus: UInt8 = 0x2B
    static let star: UInt8 = 0x2A
    static let underscore: UInt8 = 0x5F
    static let equals: UInt8 = 0x3D
    static let colon: UInt8 = 0x3A
    static let dot: UInt8 = 0x2E
    static let rightParen: UInt8 = 0x29
    static let leftBracket: UInt8 = 0x5B
    static let rightBracket: UInt8 = 0x5D

    @inline(__always) static func isSpace(_ b: UInt8) -> Bool { b == space || b == tab }
    @inline(__always) static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

    /// Lines are slices of a `String`'s UTF-8 cut at ASCII bytes, so they are always valid UTF-8.
    static func string(_ line: Line) -> String { String(validating: line, as: UTF8.self) ?? "" }

    static func isBlank(_ line: Line) -> Bool {
        for b in line where !isSpace(b) { return false }
        return true
    }

    /// Leading indentation in columns (tab stops every 4) and the index of the first non-space byte.
    static func indent(_ line: Line) -> (columns: Int, index: Int) {
        var columns = 0
        var i = line.startIndex
        while i < line.endIndex {
            let b = line[i]
            if b == space {
                columns += 1
            } else if b == tab {
                columns += 4 - columns % 4
            } else {
                break
            }
            i += 1
        }
        return (columns, i)
    }

    static func trimmed(_ line: Line) -> Line {
        var s = line.startIndex
        var e = line.endIndex
        while s < e, isSpace(line[s]) { s += 1 }
        while e > s, isSpace(line[e - 1]) { e -= 1 }
        return line[s..<e]
    }

    static func trimmedLeading(_ line: Line) -> Line {
        var s = line.startIndex
        while s < line.endIndex, isSpace(line[s]) { s += 1 }
        return line[s...]
    }

    /// Removes up to `columns` columns of leading whitespace. A tab that straddles the boundary is
    /// replaced by the spaces that remain.
    static func strip(_ line: Line, columns: Int) -> Line {
        guard columns > 0 else { return line }
        var col = 0
        var i = line.startIndex
        while col < columns, i < line.endIndex {
            let b = line[i]
            if b == space {
                col += 1
                i += 1
            } else if b == tab {
                let width = 4 - col % 4
                if col + width <= columns {
                    col += width
                    i += 1
                } else {
                    var out = [UInt8](repeating: space, count: col + width - columns)
                    out.append(contentsOf: line[(i + 1)...])
                    return out[...]
                }
            } else {
                break
            }
        }
        return line[i...]
    }

    static func contains(_ line: Line, _ byte: UInt8) -> Bool {
        for b in line where b == byte { return true }
        return false
    }

    /// Splits on `\n`, `\r\n` and lone `\r` without copying. A trailing terminator does not
    /// produce an extra empty line.
    static func splitLines(_ bytes: [UInt8]) -> [Line] {
        var lines: [Line] = []
        var start = 0
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            if b == newline {
                lines.append(bytes[start..<i])
                i += 1
                start = i
            } else if b == carriageReturn {
                lines.append(bytes[start..<i])
                i += 1
                if i < n, bytes[i] == newline { i += 1 }
                start = i
            } else {
                i += 1
            }
        }
        if start < n { lines.append(bytes[start..<n]) }
        return lines
    }
}
