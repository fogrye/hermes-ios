import Foundation

/// A stretch of a paragraph that carries `MEDIA:` delivery tags: the prose around them and the files they name.
public enum MediaTagPart: Hashable, Sendable {
    case text(String)
    /// A path on the Hermes host (`MEDIA:/tmp/report.pdf`), unquoted.
    case media(String)
}

/// `MEDIA:<path>` is how a Hermes agent delivers a file in its reply (images, documents, audio, archives). Desktop
/// turns each tag into a file card; this finds the same tags (`apps/desktop/src/lib/chat-messages/parts.ts`):
/// - `MEDIA:/path`, `MEDIA: /path`, `MEDIA:"quoted path"`, `` MEDIA:`path` ``, `MEDIA:'path'`, optionally wrapped in
///   the same quote or `**`;
/// - an unquoted path may hold spaces when it starts with `/`, `~/` or `X:\` and ends in a known file extension;
/// - any other bare value runs to the first white space, loses trailing sentence punctuation (`.,;:!?`) and must look
///   like a path (a separator, or a dot with something after it): `MEDIA:...` and `MEDIA:download` are prose.
public enum MediaTags {
    /// Known deliverable extensions (mirrors `MEDIA_DELIVERY_EXTS` of the gateway).
    static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "svg", "mp4", "mov", "avi", "mkv", "webm", "3gp", "mp3",
        "m2a", "wav", "ogg", "opus", "m4a", "flac", "pdf", "docx", "doc", "odt", "rtf", "txt", "md", "epub", "xlsx",
        "xls", "ods", "csv", "tsv", "json", "xml", "yaml", "yml", "kmz", "kml", "geojson", "gpx", "pptx", "ppt", "odp",
        "key", "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "apk", "ipa", "html", "htm", "pages", "numbers",
    ]

    /// Whether `text` could hold a tag (cheap pre-check).
    public static func mightContainTags(_ text: String) -> Bool { text.contains("MEDIA:") }

    /// The parts of `paragraph` when it holds at least one tag, `nil` otherwise. Text parts keep their line breaks;
    /// every tag is a part of its own.
    public static func parts(in paragraph: String) -> [MediaTagPart]? {
        guard mightContainTags(paragraph) else { return nil }
        var parts: [MediaTagPart] = []
        var text = ""
        var found = false
        func flush() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(.text(trimmed)) }
            text = ""
        }
        for line in paragraph.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = Substring(line)
            var consumedAny = false
            while let hit = firstTag(in: rest) {
                found = true
                consumedAny = true
                text += rest[rest.startIndex..<hit.start]
                flush()
                parts.append(.media(hit.path))
                rest = rest[hit.end...]
            }
            if consumedAny {
                // What follows the last tag on the line (and the wrapping quote residue) is prose.
                let tail = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t`\"*"))
                if !tail.isEmpty { text += tail + "\n" }
            } else {
                text += rest + "\n"
            }
        }
        flush()
        return found ? parts : nil
    }

    /// Every path of the tags in `text`, in order.
    public static func paths(in text: String) -> [String] {
        (parts(in: text) ?? []).compactMap { if case .media(let path) = $0 { path } else { nil } }
    }

    // MARK: Scanner

    private struct Hit {
        var start: Substring.Index
        var end: Substring.Index
        var path: String
    }

    private static func firstTag(in line: Substring) -> Hit? {
        var search = line.startIndex
        while let marker = line.range(of: "MEDIA:", range: search..<line.endIndex) {
            search = marker.upperBound
            // A tag starts a word: not glued to letters on its left (`XMEDIA:`).
            var start = marker.lowerBound
            if start > line.startIndex {
                let previous = line[line.index(before: start)]
                if previous.isLetter || previous.isNumber { continue }
                while start > line.startIndex, "`\"'*".contains(line[line.index(before: start)]) {
                    start = line.index(before: start)
                }
            }
            var valueStart = marker.upperBound
            while valueStart < line.endIndex, line[valueStart] == " " || line[valueStart] == "\t" {
                valueStart = line.index(after: valueStart)
            }
            guard valueStart < line.endIndex else { continue }
            if let hit = value(in: line, from: valueStart, tagStart: start) { return hit }
        }
        return nil
    }

    private static func value(in line: Substring, from valueStart: Substring.Index, tagStart: Substring.Index) -> Hit? {
        let first = line[valueStart]
        if first == "\"" || first == "'" || first == "`" {
            let afterQuote = line.index(after: valueStart)
            if let close = line[afterQuote...].firstIndex(of: first), close > afterQuote {
                let path = String(line[afterQuote..<close])
                guard isPlausible(path) else { return nil }
                return Hit(start: tagStart, end: line.index(after: close), path: path)
            }
        }
        let rest = line[valueStart...]
        if let end = anchoredPathEnd(in: rest) {
            return Hit(start: tagStart, end: end, path: String(rest[rest.startIndex..<end]))
        }
        // Bare word: to the first white space, backtick or double quote.
        var end = rest.startIndex
        while end < rest.endIndex, !rest[end].isWhitespace, rest[end] != "`", rest[end] != "\"" { end = rest.index(after: end) }
        var path = rest[rest.startIndex..<end]
        while let last = path.last, ".,;:!?".contains(last), isPlausible(String(path.dropLast())) { path = path.dropLast() }
        guard isPlausible(String(path)) else { return nil }
        return Hit(start: tagStart, end: path.endIndex, path: String(path))
    }

    /// `/…`, `~/…` or `X:\…` through the first known extension that ends a word.
    private static func anchoredPathEnd(in rest: Substring) -> Substring.Index? {
        guard let first = rest.first else { return nil }
        let anchored: Bool
        if first == "/" {
            anchored = true
        } else if rest.hasPrefix("~/") {
            anchored = true
        } else {
            let chars = Array(rest.prefix(3))
            anchored = chars.count == 3 && chars[0].isLetter && chars[1] == ":" && (chars[2] == "\\" || chars[2] == "/")
        }
        guard anchored else { return nil }
        var dot = rest.startIndex
        while let found = rest[dot...].firstIndex(of: ".") {
            dot = rest.index(after: found)
            var end = dot
            while end < rest.endIndex, rest[end].isLetter || rest[end].isNumber { end = rest.index(after: end) }
            guard end > dot, extensions.contains(rest[dot..<end].lowercased()) else { continue }
            if end == rest.endIndex || " \t`\"'*_,;:)]}".contains(rest[end]) { return end }
        }
        return nil
    }

    /// A separator, or a dot with something after it (`report.md`, `.env`, `../a.png`).
    private static func isPlausible(_ value: String) -> Bool {
        if value.contains("/") || value.contains("\\") { return true }
        guard let dot = value.firstIndex(of: "."), value.index(after: dot) < value.endIndex else { return false }
        return value[value.index(after: dot)...].first != "."
    }
}
