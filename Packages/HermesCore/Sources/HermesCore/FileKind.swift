import Foundation

/// What kind of thing a file is, as far as the browser cares: how it is previewed and which glyph its row gets.
public enum FileKind: Hashable, Sendable {
    case folder
    case brokenLink
    case markdown
    /// Prose and data as text: `.txt`, logs, CSV.
    case text
    /// A vCard.
    case contact
    /// Source and structured text (highlighted by `CodeTokenizer`).
    case code
    case image
    case pdf
    /// Office and iWork documents, RTF.
    case document
    case audio
    case video
    case archive
    /// Known not to be text (executables, databases, fonts).
    case binary
    /// An extension the table does not know: the server says whether it reads as text.
    case unknown

    /// How tapping the file shows it.
    public enum Preview: Hashable, Sendable {
        /// The server's text preview (`/api/fs/read-text`), as Markdown, highlighted code or plain text.
        case text
        /// Downloaded, then shown by QuickLook.
        case quickLook
        /// Nothing to show: the file can be downloaded and shared.
        case downloadOnly
        /// Folders open as folders.
        case none
    }

    public var preview: Preview {
        switch self {
        case .folder: .none
        case .markdown, .text, .contact, .code, .unknown: .text
        case .image, .pdf, .document, .audio, .video: .quickLook
        case .archive, .binary, .brokenLink: .downloadOnly
        }
    }

    public init(name: String, mimeType: String? = nil, isDirectory: Bool = false, isBrokenLink: Bool = false) {
        if isBrokenLink {
            self = .brokenLink
        } else if isDirectory {
            self = .folder
        } else if let byName = Self.byFileName[name.lowercased()] {
            self = byName
        } else if let byExtension = Self.byExtension[FilePaths.extension(of: name)] {
            self = byExtension
        } else if let mimeType {
            self = Self.fromMIME(mimeType)
        } else {
            self = .unknown
        }
    }

    private static func fromMIME(_ mime: String) -> Self {
        let type = mime.lowercased()
        if type.hasPrefix("image/") { return .image }
        if type.hasPrefix("audio/") { return .audio }
        if type.hasPrefix("video/") { return .video }
        if type == "application/pdf" { return .pdf }
        if type == "text/markdown" { return .markdown }
        if type.hasPrefix("text/vcard") || type.hasPrefix("text/x-vcard") { return .contact }
        if type.hasPrefix("text/") || type.hasSuffix("+xml") || type.hasSuffix("+json") || type == "application/json" { return .text }
        // The server answers application/octet-stream for every extension Python's mimetypes does not know.
        return .unknown
    }

    private static let byFileName: [String: Self] = [
        "dockerfile": .code, "makefile": .code, "gemfile": .code, "rakefile": .code, "podfile": .code, "procfile": .code,
        "license": .text, "readme": .text, "changelog": .text, "authors": .text, "notice": .text, "cmakelists.txt": .code,
        ".gitignore": .text, ".gitattributes": .text, ".editorconfig": .text, ".dockerignore": .text,
    ]

    private static let byExtension: [String: Self] = {
        var table: [String: Self] = [:]
        func add(_ kind: Self, _ extensions: String) {
            for item in extensions.split(separator: " ") { table[String(item)] = kind }
        }
        add(.markdown, "md markdown mdx")
        add(.text, "txt text log csv tsv rst out err diff patch")
        add(.contact, "vcf vcard")
        add(
            .code,
            """
            swift py pyi js mjs cjs jsx ts tsx json jsonc json5 yaml yml toml ini cfg conf env properties xml plist html htm xhtml \
            css scss sass less sh bash zsh fish ps1 bat rb erb go rs java kt kts c h cc cpp cxx hpp hh m mm cs php lua sql r dart \
            scala ex exs erl hs zig nix proto graphql gql gradle make mk cmake dockerfile tf hcl vue svelte astro ipynb lock \
            sum mod gemspec podspec xcconfig pbxproj entitlements storyboard xib strings
            """
        )
        add(.image, "png jpg jpeg gif webp heic heif heics apng bmp tiff tif svg ico avif raw dng")
        add(.pdf, "pdf")
        add(.document, "doc docx xls xlsx ppt pptx pages numbers key rtf rtfd odt ods odp epub")
        add(.audio, "mp3 m4a wav flac aac ogg opus aiff aif caf amr")
        add(.video, "mp4 mov m4v avi mkv webm mpg mpeg 3gp")
        add(.archive, "zip tar gz tgz bz2 xz 7z rar zst dmg iso pkg deb rpm apk ipa jar war")
        add(
            .binary,
            "bin dat exe dll so dylib o a class pyc pyo wasm db sqlite sqlite3 ttf otf woff woff2 ds_store bundle node dmp core"
        )
        return table
    }()
}

/// Path arithmetic on the server's POSIX paths. Pure string work: no filesystem, no normalisation beyond trailing slashes.
public enum FilePaths {
    public static func name(of path: String) -> String {
        let trimmed = trimmed(path)
        if trimmed == "/" { return "/" }
        return trimmed.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? trimmed
    }

    /// Lower-cased extension without the dot (`"tar.gz"` → `"gz"`); empty for none and for dot-files like `.zshrc`.
    public static func `extension`(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    public static func parent(of path: String) -> String? {
        let trimmed = trimmed(path)
        guard trimmed != "/", let slash = trimmed.lastIndex(of: "/") else { return nil }
        return slash == trimmed.startIndex ? "/" : String(trimmed[..<slash])
    }

    public static func join(_ folder: String, _ name: String) -> String {
        trimmed(folder) == "/" ? "/" + name : trimmed(folder) + "/" + name
    }

    public static func isSame(_ lhs: String, _ rhs: String) -> Bool { trimmed(lhs) == trimmed(rhs) }

    /// `ancestor` is a strict ancestor folder of `path`.
    public static func isAncestor(_ ancestor: String, of path: String) -> Bool {
        let base = trimmed(ancestor)
        let target = trimmed(path)
        guard base != target else { return false }
        return base == "/" ? target.hasPrefix("/") : target.hasPrefix(base + "/")
    }

    /// `path` relative to `base` (`nil` when it is not inside it); `"."` for the base itself.
    public static func relative(_ path: String, to base: String) -> String? {
        if isSame(path, base) { return "." }
        guard isAncestor(base, of: path) else { return nil }
        let prefix = trimmed(base) == "/" ? 1 : trimmed(base).count + 1
        return String(trimmed(path).dropFirst(prefix))
    }

    /// One crumb of a path bar.
    public struct Crumb: Hashable, Sendable, Identifiable {
        public var name: String
        public var path: String
        public var id: String { path }
    }

    /// The folders from `top` down to `path`, `top` first (its crumb is named `topName`, default its last component).
    /// A `path` outside `top` yields the crumbs of `path` from the filesystem root.
    public static func crumbs(for path: String, from top: String, topName: String? = nil) -> [Crumb] {
        let target = trimmed(path)
        let base = isSame(target, top) || isAncestor(top, of: target) ? trimmed(top) : "/"
        var crumbs = [Crumb(name: topName ?? (base == "/" ? "/" : name(of: base)), path: base)]
        guard let relative = relative(target, to: base), relative != "." else { return crumbs }
        var current = base
        for part in relative.split(separator: "/", omittingEmptySubsequences: true) {
            current = join(current, String(part))
            crumbs.append(Crumb(name: String(part), path: current))
        }
        return crumbs
    }

    /// A name for a new file next to `taken` names: `report.pdf` → `report 2.pdf`, `report 3.pdf`, … Case-insensitive.
    public static func uniqueName(_ name: String, avoiding taken: Set<String>) -> String {
        let lowered = Set(taken.map { $0.lowercased() })
        guard lowered.contains(name.lowercased()) else { return name }
        let dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 }
        let stem = dot.map { String(name[..<$0]) } ?? name
        let suffix = dot.map { String(name[$0...]) } ?? ""
        var counter = 2
        while lowered.contains("\(stem) \(counter)\(suffix)".lowercased()) { counter += 1 }
        return "\(stem) \(counter)\(suffix)"
    }

    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
