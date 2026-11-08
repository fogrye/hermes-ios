import Foundation
import HermesCore
import HermesMarkdown

/// The judgment calls of artifact derivation, in one place: which code blocks are substantial enough, which tools produce
/// files and which text says a file was written. Modelled on Hermes Desktop's `artifact-detect.ts` and `artifact-utils.ts`
/// with thresholds that suit a phone (a block you would want to copy or open on its own, not every two-line snippet).
enum CodeArtifactPolicy {
    // MARK: Code and pages

    struct Found {
        var kind: ArtifactKind
        /// `html`, `svg` or the canonical language name (`swift`, `python`).
        var language: String
        var title: String
        /// The title comes from the content (filename comment, declared name, `<title>`), so another block with it is a new
        /// version of the same artifact. A block titled by its language alone is its own artifact.
        var isNamed: Bool
        var text: String
    }

    static let codeMinLines = 15
    static let codeMinCharacters = 700
    /// Shell blocks are mostly commands to copy from the prose around them.
    static let shellMinLines = 25
    static let shellMinCharacters = 1500
    static let htmlDocumentMinCharacters = 160
    static let htmlFragmentMinCharacters = 400
    static let svgMinCharacters = 200

    /// Fence languages that are never an artifact: prose, terminal output, diffs and the blocks richer renderers own.
    private static let excludedLanguages: Set<String> = [
        "", "console", "diff", "patch", "listing", "log", "logs", "markdown", "md", "mermaid", "output", "plain", "plaintext",
        "shell-session", "stdout", "text", "txt", "math", "latex", "tex",
    ]
    private static let shellLanguages: Set<String> = ["bash", "sh", "shell", "zsh", "fish", "powershell", "ps1", "console"]

    /// Whether the fenced block is an artifact, and which.
    static func classify(language rawLanguage: String?, code: String) -> Found? {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let language = normalizedLanguage(rawLanguage)
        let lower = text.lowercased()

        var pageKind = HTMLSandbox.kind(forLanguage: language)
        if pageKind == nil, language.isEmpty || language == "xml", lower.hasPrefix("<svg") { pageKind = .svg }
        if let pageKind {
            switch pageKind {
            case .html:
                let isDocument = ["<!doctype html", "<html", "<head", "<body"].contains { lower.contains($0) }
                let longEnough = isDocument
                    ? text.count >= htmlDocumentMinCharacters
                    : (text.count >= htmlFragmentMinCharacters && lower.contains("<"))
                guard longEnough else { return nil }
                let title = tagText("title", in: text) ?? tagText("h1", in: text)
                return Found(kind: .page, language: "html", title: title ?? "HTML page", isNamed: title != nil, text: text)
            case .svg:
                guard lower.contains("<svg"), text.count >= svgMinCharacters else { return nil }
                let title = tagText("title", in: text)
                return Found(kind: .page, language: "svg", title: title ?? "SVG graphic", isNamed: title != nil, text: text)
            }
        }

        guard !excludedLanguages.contains(language) else { return nil }
        let lines = text.reduce(into: 1) { count, character in if character == "\n" { count += 1 } }
        let isShell = shellLanguages.contains(language)
        let enough = isShell
            ? lines >= shellMinLines || text.count >= shellMinCharacters
            : lines >= codeMinLines || text.count >= codeMinCharacters
        guard enough else { return nil }
        let canonical = CodeLanguages.canonicalName(for: language) ?? language
        if let name = filenameComment(in: text) ?? declaredName(in: text) {
            return Found(kind: .code, language: canonical, title: name, isNamed: true, text: text)
        }
        return Found(kind: .code, language: canonical, title: languageTitle(canonical), isNamed: false, text: text)
    }

    /// The first word of the info string, lowercased, without a `language-` prefix or braces (`{.python}`).
    static func normalizedLanguage(_ raw: String?) -> String {
        var word = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let end = word.firstIndex(where: { $0.isWhitespace || $0 == "{" }), end != word.startIndex { word = String(word[..<end]) }
        word = word.trimmingCharacters(in: CharacterSet(charactersIn: "{}."))
        if word.lowercased().hasPrefix("language-") { word = String(word.dropFirst("language-".count)) }
        return word.lowercased()
    }

    static func languageTitle(_ canonical: String) -> String {
        let names = [
            "swift": "Swift", "python": "Python", "javascript": "JavaScript", "typescript": "TypeScript", "cpp": "C++", "csharp": "C#",
            "objc": "Objective-C", "json": "JSON", "yaml": "YAML", "toml": "TOML", "sql": "SQL", "css": "CSS", "html": "HTML",
            "shell": "Shell", "bash": "Shell", "rust": "Rust", "go": "Go", "java": "Java", "kotlin": "Kotlin", "ruby": "Ruby",
        ]
        let name = names[canonical] ?? canonical.prefix(1).uppercased() + canonical.dropFirst()
        return canonical.isEmpty ? "Code" : "\(name) code"
    }

    /// `// app.py`, `# server.ts`, `<!-- index.html -->`, `/* main.rs */` on the first meaningful line: how models name a file.
    static func filenameComment(in code: String) -> String? {
        guard let line = code.split(whereSeparator: \.isNewline).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return nil }
        var text = line.trimmingCharacters(in: .whitespaces)
        guard let marker = ["<!--", "/*", "//", "--", "#", ";"].first(where: { text.hasPrefix($0) }) else { return nil }
        text = text.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        guard let word = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let name = String(word)
        guard name.contains("."), name.count <= 80, !name.hasPrefix("."), !name.hasSuffix(".") else { return nil }
        let ext = FilePaths.extension(of: name)
        guard (1...8).contains(ext.count), name.allSatisfy({ $0.isLetter || $0.isNumber || "._-/".contains($0) }) else { return nil }
        return name
    }

    private static let declarationKeywords: Set<String> = [
        "func", "function", "class", "struct", "enum", "protocol", "interface", "trait", "impl", "def", "fn", "actor", "module",
    ]

    /// The name of the first function, type or class the block declares.
    static func declaredName(in code: String) -> String? {
        for line in code.split(whereSeparator: \.isNewline).prefix(80) {
            let words = line.split(whereSeparator: { $0.isWhitespace })
            for (index, word) in words.enumerated() where declarationKeywords.contains(String(word)) && index + 1 < words.count {
                let name = words[index + 1].prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
                if !name.isEmpty, !name.first!.isNumber { return String(name) }
            }
        }
        return nil
    }

    /// The text of the first `<tag>…</tag>`, tags inside it removed, at most 80 characters.
    static func tagText(_ tag: String, in html: String) -> String? {
        guard let open = html.range(of: "<\(tag)", options: .caseInsensitive),
              let close = html.range(of: ">", range: open.upperBound..<html.endIndex),
              let end = html.range(of: "</\(tag)>", options: .caseInsensitive, range: close.upperBound..<html.endIndex)
        else { return nil }
        var text = ""
        var inTag = false
        for character in html[close.upperBound..<end.lowerBound] {
            if character == "<" { inTag = true } else if character == ">" { inTag = false } else if !inTag { text.append(character) }
        }
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : String(collapsed.prefix(80))
    }

    /// Identity of a named block: its title as a slug.
    static func slug(_ title: String) -> String {
        var slug = ""
        for character in title.lowercased() {
            if character.isLetter || character.isNumber {
                slug.append(character)
            } else if slug.last != "-" {
                slug.append("-")
            }
        }
        return String(slug.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(48))
    }

    /// A short stable digest (FNV-1a) of a block's text, identity of an unnamed one.
    static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
        return String(value, radix: 36)
    }

    // MARK: Producer tools

    private static let producerWords: Set<String> = [
        "create", "creation", "download", "export", "generate", "generation", "render", "save", "speech", "tts",
    ]

    /// A tool that makes files (Desktop's `ARTIFACT_PRODUCER_TOOL_RE`): `image_generate`, `text_to_speech`, `browser_vision`.
    static func isProducer(_ name: String) -> Bool {
        if name.hasPrefix("bfl_flux3_") || name == "browser_vision" { return true }
        return name.split(separator: "_").contains { producerWords.contains(String($0)) }
    }

    private static let strongKeys: Set<String> = [
        "artifact_file", "artifact_image", "artifact_path", "artifact_url", "file_created", "files_created", "file_modified",
        "files_modified", "file_written", "files_written", "generated_file", "generated_image", "generated_path", "generated_url",
        "media_tag", "output_file", "output_path", "output_url", "result_file", "result_path", "result_url", "saved_to",
        "screenshot_path",
    ]
    private static let producerKeys: Set<String> = [
        "artifact", "artifacts", "attachment", "attachments", "attachment_file", "attachment_image", "attachment_path",
        "attachment_url", "download", "downloads", "download_file", "download_path", "download_url", "audio", "audio_file",
        "audio_path", "audio_url", "image", "image_file", "image_path", "image_url", "video", "video_file", "video_path",
        "video_url", "file_path", "file_paths", "local_path", "media", "media_file", "media_path", "media_url", "path",
    ]

    /// A result key that holds a produced file, for a tool `isProducer` says makes files.
    static func isDeliveryKey(_ key: String) -> Bool {
        let key = key.lowercased()
        return strongKeys.contains(key) || producerKeys.contains(key)
    }

    /// A produced value worth an artifact: an address on the web, an absolute path, or a `MEDIA:` tag (handled by the caller).
    static func looksDelivered(_ value: String) -> Bool {
        let value = value.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("http://") || value.hasPrefix("https://") { return !isPackageDownload(value) }
        return value.hasPrefix("/") && !value.contains("\n") && value.count < 500
    }

    /// pip's own traffic is not something a chat made (Desktop #52972).
    private static func isPackageDownload(_ url: String) -> Bool {
        let lower = url.lowercased()
        if lower.hasSuffix(".whl") || lower.hasSuffix(".whl.metadata") { return true }
        return lower.contains("/packages/") && (lower.hasSuffix(".tar.gz") || lower.hasSuffix(".zip"))
    }

    /// `Screenshot path: /tmp/x.png`, how `browser_vision` reports its picture.
    static func screenshotPaths(in text: String) -> [String] {
        var paths: [String] = []
        var search = text.startIndex
        while let marker = text.range(of: "Screenshot path:", options: .caseInsensitive, range: search..<text.endIndex) {
            search = marker.upperBound
            let rest = text[marker.upperBound...].prefix { $0 != "\n" && $0 != "\r" && $0 != "<" && $0 != ">" }
            let path = rest.trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { paths.append(path) }
        }
        return paths
    }

    // MARK: Command output

    private static let writeWords = [
        "wrote ", "wrote:", "written", "saved", "saving ", "created", "generated", "exported", "rendered", "writing ",
    ]

    /// An output line that says a file was written.
    static func saysWritten(_ line: String) -> Bool {
        let lower = line.lowercased()
        return writeWords.contains { lower.contains($0) }
    }

    private static let noiseExtensions: Set<String> = ["log", "pyc", "pyo", "tmp", "lock", "cache", "swp", "pid", "o", "class"]

    /// A path a command may have produced: not a device or a cache.
    static func isProducedFile(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count < 500 else { return false }
        for prefix in ["/dev/", "/proc/", "/sys/"] where path.hasPrefix(prefix) { return false }
        let name = FilePaths.name(of: path)
        guard !name.isEmpty, name != ".DS_Store" else { return false }
        return !noiseExtensions.contains(FilePaths.extension(of: name))
    }

    /// The files a shell command writes into: `> path`, `>> path`, `1> path`, `&> path`, `-o path`, `-O path`, `--output path`,
    /// `--output=path` and `tee path`. Heredoc bodies and quoted text are not looked into.
    static func redirectTargets(in command: String) -> [String] {
        var targets: [String] = []
        var heredocEnd: String?
        for rawLine in command.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if let end = heredocEnd {
                if line.trimmingCharacters(in: .whitespaces) == end { heredocEnd = nil }
                continue
            }
            let tokens = tokenize(line)
            if let at = tokens.firstIndex(where: { $0.text.hasPrefix("<<") }) {
                var delimiter = tokens[at].text.dropFirst(2)
                if delimiter.hasPrefix("-") { delimiter = delimiter.dropFirst() }
                if delimiter.isEmpty, at + 1 < tokens.count { delimiter = Substring(tokens[at + 1].text) }
                heredocEnd = delimiter.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            }
            var index = 0
            while index < tokens.count {
                let token = tokens[index]
                defer { index += 1 }
                guard !token.quoted else { continue }
                if let target = target(at: index, in: tokens), isPlausibleTarget(target) { targets.append(target) }
            }
        }
        return targets
    }

    /// The file the token at `index` redirects or writes into, when it does.
    private static func target(at index: Int, in tokens: [Token]) -> String? {
        let text = tokens[index].text
        if [">", ">>", "1>", "1>>", "&>", "-o", "-O", "--output", "--output-file"].contains(text) {
            return index + 1 < tokens.count ? tokens[index + 1].text : nil
        }
        if text.hasPrefix("--output="), text.count > 9 { return String(text.dropFirst(9)) }
        if let glued = ["1>>", ">>", "1>", ">"].first(where: { text.hasPrefix($0) && text.count > $0.count }),
           !text.dropFirst(glued.count).hasPrefix("&") {
            return String(text.dropFirst(glued.count))
        }
        if text == "tee" {
            var next = index + 1
            while next < tokens.count, tokens[next].text.hasPrefix("-") { next += 1 }
            return next < tokens.count ? tokens[next].text : nil
        }
        return nil
    }

    private static func isPlausibleTarget(_ value: String) -> Bool {
        guard !value.isEmpty, value.count < 300, !value.hasSuffix("/"), value != "/dev/null" else { return false }
        guard let first = value.first, !"&$-(<>|;`".contains(first) else { return false }
        return !value.contains { "*?<>|;$`".contains($0) }
    }

    private struct Token {
        var text: String
        /// Wholly inside quotes: not shell syntax.
        var quoted: Bool
    }

    /// Words of a shell line: quotes group, `;` `|` `&&` end a command (they are tokens of their own).
    private static func tokenize(_ line: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var quote: Character?
        var hadUnquoted = false
        var hasToken = false
        func flush() {
            if hasToken { tokens.append(Token(text: current, quoted: !hadUnquoted)) }
            current = ""
            hadUnquoted = false
            hasToken = false
        }
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                hasToken = true
            } else if character.isWhitespace {
                flush()
            } else if character == ";" || character == "|" {
                flush()
                tokens.append(Token(text: String(character), quoted: false))
            } else {
                current.append(character)
                hadUnquoted = true
                hasToken = true
            }
        }
        flush()
        return tokens
    }

    // MARK: Replies

    /// The targets of Markdown images in `text` (`![alt](target "title")`): web addresses and paths, no `data:` pictures.
    static func imageTargets(in text: String) -> [String] {
        var targets: [String] = []
        var search = text.startIndex
        while let open = text.range(of: "![", range: search..<text.endIndex) {
            search = open.upperBound
            guard let mid = text.range(of: "](", range: open.upperBound..<text.endIndex),
                  !text[open.upperBound..<mid.lowerBound].contains("\n"),
                  let close = text.range(of: ")", range: mid.upperBound..<text.endIndex)
            else { continue }
            let inner = text[mid.upperBound..<close.lowerBound]
            guard let target = inner.split(whereSeparator: \.isWhitespace).first.map(String.init), !target.hasPrefix("data:") else {
                continue
            }
            search = close.upperBound
            if target.hasPrefix("http://") || target.hasPrefix("https://") || target.hasPrefix("/") || target.hasPrefix("./")
                || target.hasPrefix("../") || target.hasPrefix("file://") {
                targets.append(target)
            }
        }
        return targets
    }
}
