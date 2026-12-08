import Foundation
import HermesCore
import Observation

/// Where a Files screen opens.
enum FilesStart: Hashable {
    /// A folder the caller knows (the chat's working folder, a project's folder).
    case folder(String)
    /// A file the caller knows (a path in a reply, a tool row): the browser opens on its folder with the file's screen on top.
    case file(String)
    /// The agent's default working folder (`/api/fs/default-cwd`), clamped to the server's managed root.
    case profileDefault
}

/// What the file browser keeps for the signed-in account, for as long as the session lives: the server's policy, the folders
/// it has listed (a revisited folder is on screen in its first frame while it is refreshed silently), the downloads in
/// flight and the uploads.
@MainActor
@Observable
final class FilesStore {
    let service: any FilesServicing
    let preferences: FilesPreferences
    let uploads: UploadCenter
    /// Whether the server confines the browser to one root. Remembered per server, so a locked install's first frame already
    /// starts its path bar at the root.
    private(set) var policy: FilesPolicy
    /// Downloads in flight by file path (a row shows their progress).
    private(set) var downloads: [String: FileDownload] = [:]
    /// Bumped when a folder's contents changed on the server (an upload landed, a folder was made): its screen reloads.
    private(set) var changes: [String: Int] = [:]

    @ObservationIgnored private let policyStore: PerServerDefaults<FilesPolicy>
    @ObservationIgnored private let startStore: PerServerDefaults<[String: String]>
    @ObservationIgnored private var listings: [String: FileListing] = [:]
    /// Requested path → canonical path, for folders the server resolved to another name (`/tmp` → `/private/tmp`).
    @ObservationIgnored private var aliases: [String: String] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var downloadTasks: [String: (id: UUID, task: Task<URL, any Error>)] = [:]
    /// Files the viewer downloaded and still holds, newest last (by path); a file reopens from here without a download.
    @ObservationIgnored private var keptFiles: [String: KeptFile] = [:]
    @ObservationIgnored private var keptOrder: [String] = []
    @ObservationIgnored private let pictureCache = NSCache<NSString, Picture>()
    @ObservationIgnored private let cacheLimit: Int
    @ObservationIgnored private let pictures: (@Sendable (String) async throws -> Data)?

    /// `pictures`: the bytes of a picture on the host by the routes the chat's thumbnails use (`GET /api/media`, then
    /// `GET /api/fs/read-data-url`, which also reads the pictures of other agents and paths outside the media roots).
    init(
        service: any FilesServicing,
        server: String,
        defaults: UserDefaults,
        cacheLimit: Int = 64,
        pictures: (@Sendable (String) async throws -> Data)? = nil
    ) {
        self.service = service
        self.cacheLimit = cacheLimit
        self.pictures = pictures
        preferences = FilesPreferences(defaults: defaults)
        policyStore = PerServerDefaults(prefix: "files.policy.", server: server, defaults: defaults)
        startStore = PerServerDefaults(prefix: "files.start.", server: server, defaults: defaults)
        policy = policyStore.load() ?? .open
        uploads = UploadCenter(service: service)
        uploads.onFolderChanged = { [weak self] folder in self?.invalidate(folder) }
    }

    // MARK: Listings

    /// The folder as last listed, if it was. `path` may be the name the caller used or the canonical one.
    func cachedListing(_ path: String) -> FileListing? {
        listings[aliases[path] ?? path]
    }

    /// The name the server resolved `path` to, when it has listed it (`/tmp/x` is `/private/tmp/x` on a Mac).
    func canonicalPath(_ path: String) -> String { aliases[path] ?? path }

    /// Lists `path` (`nil`: the server's default folder), remembers the answer and the policy it carries.
    @discardableResult
    func list(path: String?) async throws -> FileListing {
        let listing = try await service.listFiles(path: path)
        remember(listing, requested: path)
        return listing
    }

    private func remember(_ listing: FileListing, requested: String?) {
        if listing.policy != policy {
            policy = listing.policy
            policyStore.save(listing.policy)
        }
        if let requested, requested != listing.path { aliases[requested] = listing.path }
        listings[listing.path] = listing
        order.removeAll { $0 == listing.path }
        order.append(listing.path)
        while order.count > cacheLimit {
            let evicted = order.removeFirst()
            listings[evicted] = nil
            aliases = aliases.filter { $0.value != evicted }
        }
    }

    /// A folder's contents changed on the server: its screen loads again.
    func invalidate(_ folder: String) {
        let canonical = aliases[folder] ?? folder
        changes[canonical, default: 0] += 1
    }

    func changeCount(of folder: String) -> Int { changes[aliases[folder] ?? folder] ?? 0 }

    /// Makes a folder and tells its parent's screen.
    func makeFolder(named name: String, in folder: String) async throws -> FileEntry {
        let entry = try await service.makeFolder(at: FilePaths.join(folder, name))
        invalidate(folder)
        return entry
    }

    // MARK: Start

    /// The folder `start` is known to name without asking the server: a caller's folder, or the default folder resolved on an
    /// earlier visit. A screen that has it opens in its first frame.
    func knownStart(_ start: FilesStart, profile: String?) -> String? {
        switch start {
        case let .folder(path): path
        case let .file(path): FilePaths.parent(of: path)
        case .profileDefault: startStore.load()?[profile ?? ""]
        }
    }

    struct ResolvedStart: Equatable {
        var folder: String
        /// Said when the folder asked for is not available here and the browser opened somewhere else.
        var note: String?
    }

    /// The folder `start` opens, listed (and so cached). A folder the server refuses (outside the managed root, gone, not a
    /// folder, unreadable) falls back to the server's default folder with a note; anything else (no network) throws.
    func resolve(_ start: FilesStart, profile: String?) async throws -> ResolvedStart {
        let wanted: String?
        switch start {
        case let .folder(path):
            wanted = path
        case let .file(path):
            wanted = FilePaths.parent(of: path)
        case .profileDefault:
            let cwd = try? await service.defaultDirectory(profile: profile)
            // A hosted install keeps agents' folders and the browser's root apart: the default folder may be outside it.
            wanted = cwd.flatMap { policy.allows($0) ? $0 : nil }
        }
        do {
            let listing = try await list(path: wanted)
            if case .profileDefault = start { rememberStart(listing.path, profile: profile) }
            return ResolvedStart(folder: listing.path, note: nil)
        } catch let error as FilesError where wanted != nil && Self.isFolderUnavailable(error) {
            let listing = try await list(path: nil)
            // The agent's default folder is normally outside a hosted install's root: that is not worth a note.
            if case .profileDefault = start { return ResolvedStart(folder: listing.path, note: nil) }
            let asked: String
            if case let .file(path) = start { asked = path } else { asked = wanted ?? "" }
            let note = "\(FilePaths.name(of: asked)) isn't available here. Showing \(FilePaths.name(of: listing.path))."
            return ResolvedStart(folder: listing.path, note: note)
        }
    }

    /// The entry a listed folder holds for `path`, found by name in its parent's cached listing (`nil` when the parent was
    /// never listed or does not hold it).
    func cachedEntry(forPath path: String) -> FileEntry? {
        guard let parent = FilePaths.parent(of: path), let listing = cachedListing(parent) else { return nil }
        let name = FilePaths.name(of: path)
        return listing.entries.first { $0.name == name }
    }

    private func rememberStart(_ folder: String, profile: String?) {
        var all = startStore.load() ?? [:]
        guard all[profile ?? ""] != folder else { return }
        all[profile ?? ""] = folder
        startStore.save(all)
    }

    static func isFolderUnavailable(_ error: FilesError) -> Bool {
        switch error {
        case .notFound, .outsideRoot, .denied, .notADirectory, .invalidPath: true
        default: false
        }
    }

    // MARK: Downloads

    /// Downloads `entry` into its own temporary folder and returns the file. A download already running for the same file is
    /// joined. Cancelling the caller does not stop it; `cancelDownload` does (a download that was cancelled is never joined:
    /// the next ask starts a new one).
    func download(_ entry: FileEntry) async throws -> URL {
        if let running = downloadTasks[entry.path], !running.task.isCancelled { return try await running.task.value }
        downloads[entry.path] = FileDownload()
        let service = service
        let id = UUID()
        let task = Task { [weak self] in
            let directory = FileStaging.makeDirectory()
            do {
                return try await service.download(entry, into: directory) { progress in
                    Task { @MainActor in self?.downloadProgressed(entry.path, progress, id: id) }
                }
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
        downloadTasks[entry.path] = (id, task)
        defer {
            if downloadTasks[entry.path]?.id == id {
                downloadTasks[entry.path] = nil
                downloads[entry.path] = nil
            }
        }
        return try await task.value
    }

    private func downloadProgressed(_ path: String, _ progress: TransferProgress, id: UUID) {
        // Progress arrives in bursts; a row only needs to move when the fraction visibly does.
        guard downloadTasks[path]?.id == id, let current = downloads[path] else { return }
        if let new = progress.fraction, let before = current.progress?.fraction, new - before < 0.01 { return }
        downloads[path] = FileDownload(progress: progress)
    }

    func cancelDownload(_ path: String) {
        downloadTasks[path]?.task.cancel()
    }

    // MARK: Kept files and pictures

    private struct KeptFile {
        var url: URL
        var modified: Date
        var bytes: Int64
    }

    private static let keptFileCount = 6
    private static let keptByteLimit: Int64 = 128 * 1024 * 1024

    /// The copy of `entry` the viewer kept, if the host's file has not changed since (a file without a modification time is
    /// never trusted).
    func keptFile(for entry: FileEntry) -> URL? {
        guard let modified = entry.modified, let kept = keptFiles[entry.path], kept.modified == modified,
              FileManager.default.fileExists(atPath: kept.url.path) else { return nil }
        keptOrder.removeAll { $0 == entry.path }
        keptOrder.append(entry.path)
        return kept.url
    }

    /// Keeps a downloaded file for the next opening and returns where it lives now (the file moves into the store's own
    /// folder; the caller must not delete it). A file that cannot be kept stays where it was, and `nil` modified time keeps nothing.
    func keep(_ url: URL, for entry: FileEntry) -> URL {
        guard let modified = entry.modified else { return url }
        let directory = FileStaging.makeDirectory()
        let destination = directory.appendingPathComponent(url.lastPathComponent)
        guard (try? FileManager.default.moveItem(at: url, to: destination)) != nil else {
            try? FileManager.default.removeItem(at: directory)
            return url
        }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        forget(entry.path)
        let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        keptFiles[entry.path] = KeptFile(url: destination, modified: modified, bytes: bytes)
        keptOrder.append(entry.path)
        while keptOrder.count > Self.keptFileCount || keptBytes > Self.keptByteLimit, keptOrder.count > 1 {
            forget(keptOrder[0])
        }
        return destination
    }

    private var keptBytes: Int64 { keptFiles.values.reduce(0) { $0 + $1.bytes } }

    private func forget(_ path: String) {
        keptOrder.removeAll { $0 == path }
        if let kept = keptFiles.removeValue(forKey: path) {
            try? FileManager.default.removeItem(at: kept.url.deletingLastPathComponent())
        }
    }

    private func pictureKey(_ entry: FileEntry) -> NSString? {
        entry.modified.map { "\(entry.path)|\($0.timeIntervalSince1970)|\(entry.size ?? -1)" as NSString }
    }

    /// The decoded picture of `entry` if the viewer showed it before and the host's file has not changed.
    func cachedPicture(for entry: FileEntry) -> Picture? {
        pictureKey(entry).flatMap { pictureCache.object(forKey: $0) }
    }

    func cache(_ picture: Picture, for entry: FileEntry) {
        if let key = pictureKey(entry) { pictureCache.setObject(picture, forKey: key) }
    }

    /// The bytes of a picture on the host. The routes the chat's thumbnails use come first (the same answer, whoever wrote the
    /// picture: this device, another client, another agent); a picture they do not serve is downloaded as a file, and that
    /// failure is the one the caller sees.
    func pictureData(_ entry: FileEntry) async throws -> Data {
        if let pictures {
            do {
                return try await pictures(entry.path)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Falls through to the download.
            }
        }
        let file = try await download(entry)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file) }.value
    }

    // MARK: Session end

    /// The session ended: uploads and downloads in flight are cancelled and the queue is dropped, so nothing reaches the
    /// old server afterwards.
    func stop() {
        uploads.stop()
        downloadTasks.values.forEach { $0.task.cancel() }
        downloadTasks = [:]
        downloads = [:]
        Array(keptFiles.keys).forEach(forget)
        pictureCache.removeAllObjects()
    }

    func isDownloading(_ path: String) -> Bool { downloads[path] != nil }
}

/// A download in flight; `progress` is `nil` until the server says how much to expect.
struct FileDownload: Equatable {
    var progress: TransferProgress?
}

/// Where downloaded files wait to be shown or shared.
nonisolated enum FileStaging {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("hermes-files", isDirectory: true) }

    static func makeDirectory() -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Files a previous run left behind (a share sheet that never reported back, a killed app). Called once, at launch,
    /// off the main actor: never while a session's downloads or a Quick Look / share sheet may be using the directory.
    static func purgeAbandoned() {
        try? FileManager.default.removeItem(at: root)
    }
}
