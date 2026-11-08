import Foundation

/// The two shapes of a diff the gateway hands out, as one: the stored/streamed `inline_diff` of `write_file` and `patch`
/// (a "review diff" line, then per file `a/x → b/x` in ANSI colours and the hunks) and the raw unified diff in a patch result
/// (`--- a/x`, `+++ b/x`, hunks). Both become plain unified text, split per file.
enum ArtifactDiffText {
    /// One file's part of a diff.
    struct Section {
        /// The path the header names (the new side, else the old one) without its `a/` / `b/` prefix.
        var path: String
        var diff: ArtifactDiff
    }

    /// `text` without ANSI escape sequences (`ESC [ … letter`).
    static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        var result = String.UnicodeScalarView()
        var scalars = text.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            guard scalar == "\u{1B}" else {
                result.append(scalar)
                continue
            }
            guard let next = scalars.next() else { break }
            guard next == "[" else { continue }
            // Parameters and intermediates, then one final byte.
            while let code = scalars.next() {
                if (0x40...0x7E).contains(code.value) { break }
            }
        }
        return String(result)
    }

    /// The unified lines of `diff`: colours gone, the "review diff" banner dropped, an inline `a/x → b/x` header turned into
    /// the `--- a/x` / `+++ b/x` pair.
    private static func unifiedLines(of diff: String) -> [String] {
        var lines: [String] = []
        for rawLine in stripANSI(diff).split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.contains("┊"), line.contains("review diff") { continue }
            if line.hasPrefix("a/"), let arrow = line.range(of: " → b/") {
                lines.append("--- " + line[..<arrow.lowerBound])
                lines.append("+++ b/" + line[arrow.upperBound...])
                continue
            }
            lines.append(line)
        }
        return lines
    }

    /// The diff of every file in `diff`, in order. Text with no hunk gives no section.
    static func sections(from diff: String) -> [Section] {
        let lines = unifiedLines(of: diff)
        var sections: [Section] = []
        var header: [String] = []
        var body: [String] = []
        var from = ""
        var to = ""
        var open = false

        func flush() {
            defer {
                header = []
                body = []
                open = false
            }
            guard open else { return }
            while body.last?.isEmpty == true { body.removeLast() }
            var added = 0
            var removed = 0
            var firstHunk: String?
            for line in body {
                if line.hasPrefix("@@") {
                    if firstHunk == nil { firstHunk = line }
                } else if firstHunk != nil {
                    if line.hasPrefix("+") { added += 1 } else if line.hasPrefix("-") { removed += 1 }
                }
            }
            guard let firstHunk else { return }
            let isCreation = (from == "/dev/null" || firstHunk.hasPrefix("@@ -0,0 ")) && removed == 0
            let path = cleanPath(to == "/dev/null" || to.isEmpty ? from : to)
            let text = (header + body).joined(separator: "\n") + "\n"
            sections.append(Section(path: path, diff: ArtifactDiff(text: text, added: added, removed: removed, isCreation: isCreation)))
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("--- "), index + 1 < lines.count, lines[index + 1].hasPrefix("+++ ") {
                flush()
                from = fileName(inHeader: line)
                to = fileName(inHeader: lines[index + 1])
                header = [line, lines[index + 1]]
                open = true
                index += 2
                continue
            }
            if open { body.append(line) }
            index += 1
        }
        flush()
        return sections
    }

    /// `--- a/x.py\t2026-…` → `a/x.py`.
    private static func fileName(inHeader line: String) -> String {
        let name = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
        return name.components(separatedBy: "\t")[0]
    }

    /// `a//private/x` / `b/src/x.py` → `/private/x` / `src/x.py`.
    static func cleanPath(_ path: String) -> String {
        path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
    }
}
