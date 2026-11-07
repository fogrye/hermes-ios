import Foundation

/// One line of a unified diff with its classification: `.inserted` (`+…`), `.deleted` (`-…`), `.meta` (file and
/// hunk headers, `index …`, `\ No newline…`) or `.plain` (context lines and anything else). `text` is the
/// whole line without its line break, including the leading `+` / `-` / space.
public struct DiffLine: Hashable, Sendable {
    public var kind: CodeToken.Kind
    public var text: String

    public init(kind: CodeToken.Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public enum DiffParser {
    /// Splits `code` on `\n` (a `\r` before it is dropped) and classifies every line. A trailing empty line
    /// (the text after the final newline) is not returned.
    ///
    /// `---` / `+++` are file headers before the first hunk of a file, or when a `---` line is directly followed
    /// by a `+++` line (and that `+++` line). Inside a hunk a line starting `--` / `++` is a removed / added
    /// line whose own text starts with `-` / `+`.
    public static func lines(_ code: String) -> [DiffLine] {
        let bytes = Array(code.utf8)
        return DiffClassifier.classify(bytes).map { line in
            DiffLine(kind: line.kind, text: String(validating: bytes[line.start..<line.end], as: UTF8.self) ?? "")
        }
    }
}

/// Byte-level line classifier shared by `DiffParser` and the `diff` highlighter.
enum DiffClassifier {
    struct Line {
        var kind: CodeToken.Kind
        /// Byte range of the line without its line break.
        var start: Int
        var end: Int
    }

    private static let headerPrefixes: [StaticString] = [
        "index ", "new file mode", "deleted file mode", "old mode", "new mode", "similarity index",
        "dissimilarity index", "rename from", "rename to", "copy from", "copy to", "Binary files ",
        "GIT binary patch", "Index: ", "====",
    ]

    static func classify(_ b: [UInt8]) -> [Line] {
        var lines: [Line] = []
        var start = 0
        var inHunk = false
        var afterFileHeader = false
        while start < b.count {
            var eol = start
            while eol < b.count, b[eol] != 0x0A { eol += 1 }
            var end = eol
            if end > start, b[end - 1] == 0x0D { end -= 1 }
            let line = ByteLine(bytes: b, start: start, end: end)
            var kind = CodeToken.Kind.plain
            var isFileHeader = false

            if line.hasPrefix("diff --git") || line.hasPrefix("diff -") || (!inHunk && line.hasPrefix("diff ")) {
                kind = .meta
                inHunk = false
            } else if line.hasPrefix("@@") {
                kind = .meta
                inHunk = true
            } else if line.first == 0x5C {
                kind = .meta
            } else if line.hasPrefix("---") {
                let nextIsAddedHeader = ByteLine(bytes: b, start: eol + 1, end: b.count).hasPrefix("+++")
                if !inHunk || nextIsAddedHeader {
                    kind = .meta
                    isFileHeader = true
                    inHunk = false
                } else {
                    kind = .deleted
                }
            } else if line.hasPrefix("+++") {
                kind = !inHunk || afterFileHeader ? .meta : .inserted
            } else if line.first == 0x2D {
                kind = .deleted
            } else if line.first == 0x2B {
                kind = .inserted
            } else if !inHunk, headerPrefixes.contains(where: { line.hasPrefix($0) }) {
                kind = .meta
            }
            lines.append(Line(kind: kind, start: start, end: end))
            afterFileHeader = isFileHeader
            start = eol + 1
        }
        return lines
    }

    private struct ByteLine {
        let bytes: [UInt8]
        let start: Int
        let end: Int

        var first: UInt8 { start < end ? bytes[start] : 0 }

        func hasPrefix(_ prefix: StaticString) -> Bool {
            let count = prefix.utf8CodeUnitCount
            guard start + count <= end else { return false }
            let base = prefix.utf8Start
            for k in 0..<count where bytes[start + k] != base[k] { return false }
            return true
        }
    }
}

extension CodeLexer {
    /// Line-level diff highlighting: every classified line is one token without its newline.
    mutating func runDiff() {
        for line in DiffClassifier.classify(b) where line.kind != .plain {
            emit(line.kind, line.start, line.end)
        }
    }
}
