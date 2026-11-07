import Foundation

// The dashboard's managed-files surface as Hermes Agent 0.22.7 serves it (`hermes_cli/web_routers/files.py`):
// `GET /api/files` lists a folder (name, path, size, mtime, mime type, and the policy: `locked_root` / `can_change_path`),
// `GET /api/fs/read-text` reads the start of a text file (512 KiB at most, `truncated` says when it was cut),
// `GET /api/files/download` streams any file up to 100 MiB (media files of any size through `GET /api/files/stream`),
// `POST /api/files/upload` (JSON data URL) and `/api/files/upload-stream` (multipart) write a file, `POST /api/files/mkdir`
// makes a folder, `GET /api/fs/default-cwd` names the profile's working folder. Denylisted names (`.env*`, `auth.json`,
// credential folders, …) are never listed and refuse every read, so the client never sees them.

// MARK: - Listing

/// One row of a folder listing.
public struct FileEntry: Identifiable, Hashable, Sendable, Codable {
    public var name: String
    /// Absolute path on the host (canonical: symlinked folders are resolved).
    public var path: String
    public var isDirectory: Bool
    /// A symbolic link whose target is missing: listed, but it opens nothing.
    public var isBrokenLink: Bool
    /// Bytes; `nil` for folders and broken links.
    public var size: Int64?
    public var modified: Date?
    public var mimeType: String?

    /// Name and path: a symbolic link lists under its own name but carries its target's path, so the path alone is not unique.
    public var id: String { "\(path)\u{0}\(name)" }

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        isBrokenLink: Bool = false,
        size: Int64? = nil,
        modified: Date? = nil,
        mimeType: String? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.isBrokenLink = isBrokenLink
        self.size = size
        self.modified = modified
        self.mimeType = mimeType
    }

    public var kind: FileKind { FileKind(name: name, mimeType: mimeType, isDirectory: isDirectory, isBrokenLink: isBrokenLink) }

    /// A dot-name, or one of the build and dependency folders the stock `/api/fs/list` never lists (`.git`, `node_modules`, …).
    public var isHidden: Bool { name.hasPrefix(".") || Self.conventionallyHidden.contains(name) }

    static let conventionallyHidden: Set<String> = [
        "node_modules", "venv", "build", "dist", "target", "__pycache__",
    ]

    private enum CodingKeys: String, CodingKey {
        case name, path, size, mtime
        case isDirectory = "is_directory"
        case isBrokenLink = "broken_link"
        case mimeType = "mime_type"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? FilePaths.name(of: path)
        isDirectory = (try? container.decodeIfPresent(Bool.self, forKey: .isDirectory)) ?? false
        isBrokenLink = (try? container.decodeIfPresent(Bool.self, forKey: .isBrokenLink)) ?? false
        size = (try? container.decodeIfPresent(Double.self, forKey: .size)).map { Int64($0) }
        modified = (try? container.decodeIfPresent(Double.self, forKey: .mtime)).map(Date.init(timeIntervalSince1970:))
        mimeType = try? container.decodeIfPresent(String.self, forKey: .mimeType)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(path, forKey: .path)
        try container.encode(isDirectory, forKey: .isDirectory)
        try container.encode(isBrokenLink, forKey: .isBrokenLink)
        try container.encodeIfPresent(size, forKey: .size)
        try container.encodeIfPresent(modified?.timeIntervalSince1970, forKey: .mtime)
        try container.encodeIfPresent(mimeType, forKey: .mimeType)
    }
}

/// Where the server lets the client browse: a hosted install is locked to a root (`locked_root`, `can_change_path` false);
/// a plain install browses the whole host starting at the user's home.
public struct FilesPolicy: Hashable, Sendable, Codable {
    public var lockedRoot: String?
    public var canChangePath: Bool

    public init(lockedRoot: String?, canChangePath: Bool) {
        self.lockedRoot = lockedRoot
        self.canChangePath = canChangePath
    }

    /// What a client assumes until the first listing answers: no lock.
    public static let open = Self(lockedRoot: nil, canChangePath: true)

    /// `path` as the server would accept it: inside the locked root, or anywhere when there is none.
    public func allows(_ path: String) -> Bool {
        guard let lockedRoot else { return true }
        return FilePaths.isSame(path, lockedRoot) || FilePaths.isAncestor(lockedRoot, of: path)
    }

    /// The topmost folder the user can reach: the locked root, else the filesystem root.
    public var topFolder: String { lockedRoot ?? "/" }
}

/// `GET /api/files?path=`.
public struct FileListing: Hashable, Sendable, Decodable {
    /// The canonical path of the listed folder (what the server resolved the request to).
    public var path: String
    /// The folder above, `nil` at the top of what the server lets the client reach.
    public var parent: String?
    public var entries: [FileEntry]
    public var policy: FilesPolicy

    public init(path: String, parent: String?, entries: [FileEntry], policy: FilesPolicy = .open) {
        self.path = path
        self.parent = parent
        self.entries = entries
        self.policy = policy
    }

    private enum CodingKeys: String, CodingKey {
        case path, parent, entries
        case lockedRoot = "locked_root"
        case root
        case canChangePath = "can_change_path"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        parent = try? container.decodeIfPresent(String.self, forKey: .parent)
        // One bad row never hides the folder.
        entries = (try? container.decode([Lossy<FileEntry>].self, forKey: .entries))?.compactMap(\.value) ?? []
        let locked = (try? container.decodeIfPresent(String.self, forKey: .lockedRoot))
            ?? (try? container.decodeIfPresent(String.self, forKey: .root))
        let canChange = try? container.decodeIfPresent(Bool.self, forKey: .canChangePath)
        policy = FilesPolicy(lockedRoot: locked, canChangePath: canChange ?? (locked == nil))
    }

    private struct Lossy<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }
}

// MARK: - Text preview

/// `GET /api/fs/read-text`: the start of a file as text.
public struct FileText: Hashable, Sendable, Decodable {
    public var path: String
    public var text: String
    /// The file's size on disk, not the length of `text`.
    public var byteSize: Int64
    /// The server found NUL bytes (or mostly control characters) in the start of the file; `text` is not readable.
    public var isBinary: Bool
    /// The server cut the text at its preview cap (512 KiB).
    public var isTruncated: Bool
    public var mimeType: String?

    /// The most the server returns of one file.
    public static let previewLimit: Int64 = 512 * 1024

    public init(path: String, text: String, byteSize: Int64, isBinary: Bool = false, isTruncated: Bool = false, mimeType: String? = nil) {
        self.path = path
        self.text = text
        self.byteSize = byteSize
        self.isBinary = isBinary
        self.isTruncated = isTruncated
        self.mimeType = mimeType
    }

    private enum CodingKeys: String, CodingKey {
        case path, text, binary, truncated, byteSize, mimeType
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        byteSize = (try? container.decodeIfPresent(Double.self, forKey: .byteSize)).map { Int64($0) } ?? Int64(text.utf8.count)
        isBinary = (try? container.decodeIfPresent(Bool.self, forKey: .binary)) ?? false
        isTruncated = (try? container.decodeIfPresent(Bool.self, forKey: .truncated)) ?? false
        mimeType = try? container.decodeIfPresent(String.self, forKey: .mimeType)
    }
}

// MARK: - Transfers

/// Bytes moved so far by a download or upload; `total` is `nil` while the server has not said how much to expect.
public struct TransferProgress: Hashable, Sendable {
    public var completed: Int64
    public var total: Int64?

    public init(completed: Int64, total: Int64?) {
        self.completed = completed
        self.total = total
    }

    /// 0…1, `nil` when the total is unknown.
    public var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}

/// Why a files call failed, in the user's terms. Anything not listed stays a `DashboardError`.
public enum FilesError: Error, Equatable, Sendable {
    /// The server has no file browser (a route answers a bare 404).
    case unavailable
    case notFound
    case notADirectory
    case notAFile
    /// The folder or file refuses (permissions, the credential denylist, or a path outside the managed root).
    case denied(String?)
    case outsideRoot
    /// A download over the server's 100 MiB cap, or an upload over it.
    case tooLarge
    /// An upload without overwrite met a file of that name.
    case exists
    /// The file is a database the server has open; it can be read once the connection is closed.
    case busy(String)
    /// The server refused the name or path.
    case invalidPath(String)
}

// MARK: - Service

public protocol FilesServicing: Sendable {
    /// `GET /api/files`: a folder's entries and the policy. `nil` is the server's default folder (the locked root, else
    /// home). Throws `FilesError`.
    func listFiles(path: String?) async throws -> FileListing
    /// `GET /api/fs/default-cwd`: the folder a new chat of `profile` starts in. May lie outside a locked root.
    func defaultDirectory(profile: String?) async throws -> String
    /// `GET /api/fs/read-text`: the start of a file as text.
    func readText(path: String, profile: String?) async throws -> FileText
    /// Downloads a file into `directory` under its own name and returns the file. The bytes go to disk, never to memory.
    /// Cancelling the calling task cancels the transfer and removes the partial file.
    func download(
        _ entry: FileEntry, into directory: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> URL
    /// Uploads the file at `fileURL` to `path` (absolute, the new file's full path). Without `overwrite` an existing file
    /// of that name is `FilesError.exists`. Small files go as one JSON request, larger ones as a multipart stream.
    func upload(
        fileAt fileURL: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> FileEntry
    /// `POST /api/files/mkdir`. A folder that exists already is returned as is (the server does not complain).
    func makeFolder(at path: String) async throws -> FileEntry
}
