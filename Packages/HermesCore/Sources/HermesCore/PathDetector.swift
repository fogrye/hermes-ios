import Foundation

/// A file or folder path found in text.
public struct DetectedPath: Hashable, Sendable {
    /// The path as written, without a `:12` / `:12:5` / `#L12` position and without punctuation around it.
    public var text: String
    /// The line the text points at (`src/main.py:42`), when it names one.
    public var line: Int?
    /// Where `text` (and its position suffix) sits in the string that was searched.
    public var range: Range<String.Index>
    /// Written with a trailing slash: it names a folder.
    public var isFolder: Bool

    public init(text: String, line: Int? = nil, range: Range<String.Index>, isFolder: Bool = false) {
        self.text = text
        self.line = line
        self.range = range
        self.isFolder = isFolder
    }
}

/// Finds the file paths a reply, a tool call or a tool result talks about, so they can open in the file browser. Pure string
/// work, tuned against false positives: an inline code span such as `console.log`, `a/b` or `GET /api/files` is code, not a
/// file. Only text that is clearly a path is reported: a known file extension, a trailing slash, or (with the chat's folder
/// given) an absolute path inside it.
public enum PathDetector {
    /// The whole of `code` (an inline code span) as one path, or `nil` when it is anything else. `cwd` is the chat's folder:
    /// an absolute path inside it needs no extension (`/work/beacon/src`).
    public static func path(inCode code: String, cwd: String? = nil) -> DetectedPath? {
        guard let start = code.firstIndex(where: { !$0.isWhitespace }),
              let last = code.lastIndex(where: { !$0.isWhitespace })
        else { return nil }
        return parse(code[start...last], cwd: cwd)
    }

    /// Every path in `text` (prose, a command, a tool result), in order. Words are separated by whitespace, quotes, backticks,
    /// brackets and a comma; trailing sentence punctuation is not part of a path.
    public static func paths(in text: String, cwd: String? = nil) -> [DetectedPath] {
        var found: [DetectedPath] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, isSeparator(text[index]) { index = text.index(after: index) }
            let start = index
            while index < text.endIndex, !isSeparator(text[index]) { index = text.index(after: index) }
            guard start < index else { break }
            var word = text[start..<index]
            // `--path=src/main.py`: the path follows the last `=` of the word.
            if let equals = word.lastIndex(of: "="), word.first == "-" || word.contains("=") {
                word = word[word.index(after: equals)...]
            }
            while let last = word.last, ".,;:!?".contains(last) { word = word.dropLast() }
            if let detected = parse(word, cwd: cwd) { found.append(detected) }
        }
        return found
    }

    /// The absolute path `path` stands for in the folder `cwd`, with `.` and `..` collapsed. `nil` when it is relative and
    /// there is no folder to start from, starts with `~` (the server's home is not known here) or climbs out of the root.
    public static func resolve(_ path: String, cwd: String?) -> String? {
        guard !path.isEmpty, !path.hasPrefix("~") else { return nil }
        let full: String
        if path.hasPrefix("/") {
            full = path
        } else if let cwd, cwd.hasPrefix("/") {
            full = cwd + "/" + path
        } else {
            return nil
        }
        var parts: [Substring] = []
        for part in full.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    // MARK: Internals

    /// Extensions that make a bare name a file (`README.md`, `main.py`). The other extensions the browser knows (`.log`,
    /// `.sum`, `.lock`, `.env`: `console.log`, `Math.sum`) make a file only with a directory in front.
    private static let strongExtensions: Set<String> = [
        "md", "markdown", "mdx", "txt", "py", "swift", "js", "mjs", "ts", "tsx", "jsx", "json", "yaml", "yml", "toml", "html",
        "css", "scss", "sh", "rb", "go", "rs", "java", "kt", "c", "cpp", "h", "hpp", "m", "mm", "cs", "php", "lua", "sql", "pdf",
        "png", "jpg", "jpeg", "gif", "svg", "csv", "tsv", "ipynb", "xml", "plist", "xcconfig", "pbxproj", "gradle", "dart", "vue",
        "svelte", "ini", "cfg", "conf", "tf", "proto", "zip", "tar", "gz",
    ]

    private static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || "\"'`()[]{}<>,|;".contains(character)
    }

    /// Characters a path may hold. Spaces, shell syntax and URL bits are out.
    private static func isPathCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "._-+@~/#%".contains(character)
    }

    private static func parse(_ word: Substring, cwd: String?) -> DetectedPath? {
        guard !word.isEmpty, word.count <= 400 else { return nil }
        // The position suffix: `:12`, `:12:5`, `#L12`.
        var body = word
        var line: Int?
        if let hash = body.range(of: "#L", options: .backwards), let number = Int(body[hash.upperBound...].prefix { $0.isNumber }),
           body[hash.upperBound...].allSatisfy({ $0.isNumber || $0 == "-" || $0 == "L" }) {
            line = number
            body = body[..<hash.lowerBound]
        } else {
            var rest = body
            var numbers: [Int] = []
            while let colon = rest.lastIndex(of: ":"), let number = Int(rest[rest.index(after: colon)...]), numbers.count < 2 {
                numbers.append(number)
                rest = rest[..<colon]
            }
            if let first = numbers.last {
                line = first
                body = rest
            }
        }
        guard !body.isEmpty, body.allSatisfy(isPathCharacter) else { return nil }
        let path = String(body)
        guard !path.contains("//"), !path.hasPrefix("-"), !path.hasPrefix("#"), !path.hasSuffix("#") else { return nil }
        let isFolder = path.hasSuffix("/") && path.count > 1
        let name = isFolder ? "" : FilePaths.name(of: path)
        guard isFolder || !name.isEmpty, name != "." , name != ".." else { return nil }
        guard isConfident(path, name: name, isFolder: isFolder, cwd: cwd) else { return nil }
        return DetectedPath(text: path, line: line, range: word.startIndex..<word.endIndex, isFolder: isFolder)
    }

    private static func isConfident(_ path: String, name: String, isFolder: Bool, cwd: String?) -> Bool {
        if isFolder { return path.count > 1 && (path.contains("/") || path.hasPrefix(".")) && path != "./" }
        let hasDirectory = path.dropFirst().contains("/")
        let ext = FilePaths.extension(of: name)
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        // A version or a number (`1.2.3`, `0.5`): never a file.
        if !ext.isEmpty, stem.allSatisfy({ $0.isNumber || $0 == "." }) { return false }
        if !ext.isEmpty, FileKind(name: name) != .unknown { return hasDirectory || strongExtensions.contains(ext) }
        // Dot-files and names the table knows (`Makefile`, `.gitignore`) need a directory: `.env` alone is prose.
        if FileKind(name: name) != .unknown, hasDirectory { return true }
        // No extension: only an absolute path inside the chat's folder.
        if path.hasPrefix("/"), let cwd, let resolved = resolve(path, cwd: nil) {
            return FilePaths.isSame(cwd, resolved) || FilePaths.isAncestor(cwd, of: resolved)
        }
        return false
    }
}
