import Foundation

/// The hand-off folder. The extension stages a share (files first, the manifest last, then one rename), the app lists,
/// claims and removes them. A share is visible to the app only once complete: its folder is built as `<id>.staging`.
public struct ShareImportStore: Sendable {
    public let container: ShareContainer

    public init(container: ShareContainer) {
        self.container = container
    }

    public enum StoreError: Error, Equatable {
        case invalidID
    }

    // MARK: Writing (the extension)

    /// A folder to copy a share's files into before `commit`. Created empty; an earlier one with the same id goes.
    public func beginStaging(id: String) throws -> URL {
        let directory = try stagingDirectory(id: id)
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Publishes the share: writes the manifest into its staging folder and renames the folder to the share's id.
    public func commit(_ manifest: ShareImport) throws {
        let staging = try stagingDirectory(id: manifest.id)
        let final = try directory(id: manifest.id, in: container.pending)
        let encoder = ShareContextStore.encoder
        try encoder.encode(manifest).write(to: staging.appendingPathComponent(Self.manifestName), options: .atomic)
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: final)
        try fileManager.moveItem(at: staging, to: final)
    }

    /// Throws away a share that was staged but never committed (the user cancelled).
    public func abandonStaging(id: String) {
        guard let directory = try? stagingDirectory(id: id) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Reading (the app)

    /// The shares waiting, oldest first. Folders without a readable manifest are not shares and are left alone.
    public func pending() -> [ShareImport] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: container.pending.path)) ?? []
        return names.compactMap { name in
            guard !name.hasSuffix(Self.stagingSuffix), Self.isValid(id: name) else { return nil }
            return manifest(in: container.pending.appendingPathComponent(name, isDirectory: true))
        }
        .sorted { $0.createdAt < $1.createdAt }
    }

    /// Takes a share over: moves it out of `Pending` (a rename, so two callers never both get it) and returns it.
    public func claim(id: String) -> ClaimedShare? {
        guard let source = try? directory(id: id, in: container.pending), let manifest = manifest(in: source),
              let target = try? directory(id: id, in: container.claimed) else { return nil }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: container.claimed, withIntermediateDirectories: true)
            try? fileManager.removeItem(at: target)
            try fileManager.moveItem(at: source, to: target)
        } catch {
            return nil
        }
        return ClaimedShare(manifest: manifest, directory: target)
    }

    /// Takes over the share `id`, or the oldest waiting one when `id` is `nil`, for the account signed in to the gateway
    /// `serverID`. A share stamped for another gateway is never handed over: when asked for by id it is dropped (the
    /// session it was made in is gone), otherwise it is skipped and stays for its own account. Shares without a stamp
    /// (made before it existed) go to anyone.
    public func claim(id: String?, forServer serverID: String) -> ClaimedShare? {
        let waiting = pending()
        func isFor(_ share: ShareImport) -> Bool { share.destination.serverID.map { $0 == serverID } ?? true }
        guard let id else {
            return waiting.first(where: isFor).flatMap { claim(id: $0.id) }
        }
        if let share = waiting.first(where: { $0.id == id }), !isFor(share) {
            if claim(id: id) != nil { finish(id: id) }
            return nil
        }
        return claim(id: id)
    }

    /// Removes a claimed share's files (the app has them in memory or has given up on them).
    public func finish(id: String) {
        guard let directory = try? directory(id: id, in: container.claimed) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Puts claims nobody finished back in `Pending`: the app was killed (or froze and was closed) after taking a share
    /// over but before its text and files were sent, so the next launch offers them again. Call once per launch, before
    /// anything claims. A claim whose share is already pending again is dropped.
    public func restoreClaimed() {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: container.claimed.path)) ?? []
        for name in names where Self.isValid(id: name) {
            guard let source = try? directory(id: name, in: container.claimed), manifest(in: source) != nil,
                  let target = try? directory(id: name, in: container.pending) else { continue }
            try? fileManager.createDirectory(at: container.pending, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: target.path) {
                try? fileManager.removeItem(at: source)
            } else {
                try? fileManager.moveItem(at: source, to: target)
            }
        }
    }

    /// Removes shares nobody opened and claims nobody finished (the app was killed while loading).
    public func purge(olderThan lifetime: TimeInterval = ShareLimits.pendingLifetime, now: Date = Date()) {
        let fileManager = FileManager.default
        for folder in [container.pending, container.claimed] {
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names {
                let url = folder.appendingPathComponent(name, isDirectory: true)
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, now.timeIntervalSince(modified) > lifetime { try? fileManager.removeItem(at: url) }
            }
        }
    }

    // MARK: Paths

    static let manifestName = "manifest.json"
    static let stagingSuffix = ".staging"

    /// Ids are file names: a UUID, never a path.
    static func isValid(id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private func directory(id: String, in folder: URL) throws -> URL {
        guard Self.isValid(id: id) else { throw StoreError.invalidID }
        return folder.appendingPathComponent(id, isDirectory: true)
    }

    private func stagingDirectory(id: String) throws -> URL {
        guard Self.isValid(id: id) else { throw StoreError.invalidID }
        return container.pending.appendingPathComponent(id + Self.stagingSuffix, isDirectory: true)
    }

    /// The folder a share's files are staged in (`beginStaging` created it).
    public func stagingDirectory(forShare id: String) throws -> URL {
        try stagingDirectory(id: id)
    }

    private func manifest(in directory: URL) -> ShareImport? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(Self.manifestName)),
              let manifest = try? ShareContextStore.decoder.decode(ShareImport.self, from: data),
              manifest.version <= ShareImport.currentVersion else { return nil }
        return manifest
    }
}
