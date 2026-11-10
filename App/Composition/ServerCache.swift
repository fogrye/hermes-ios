import CryptoKit
import Foundation
import Synchronization

/// Everything one server leaves in Caches, in one directory (`Caches/Servers/<digest>/`): the Chats and Schedules list
/// snapshots, the chat previews, the project tree and the agent looks. Replaceable data only: losing it means the first
/// frame draws samples again.
///
/// All writes of a server go through one serial writer, so they are ordered (a write that was issued earlier never lands
/// after a later one) and run off the main actor; the encoding runs there too. Sign-out wipes the directory (`wipe()`):
/// writes issued before it are dropped, and so is everything this object is asked to write afterwards, so an account's
/// chat titles never outlive it on disk. Reads are synchronous and happen once, when a model is made.
nonisolated final class ServerCache: Sendable {
    static let folder = "Servers"

    /// `nil` where Caches cannot be found.
    let directory: URL?
    private let writer: ServerCacheWriter
    private let isClosed = Mutex(false)

    /// `base` replaces the Caches directory (tests).
    init(server: String, directory base: URL? = nil) {
        let caches = base ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let digest = Self.digest(server: server)
        let directory = caches?.appendingPathComponent(Self.folder, isDirectory: true).appendingPathComponent(digest, isDirectory: true)
        self.directory = directory
        writer = ServerCacheWriter.shared(for: directory)
        guard let caches, let directory else { return }
        LegacyCaches.migrate(digest: digest, from: caches, to: directory)
        if base == nil { LegacyCaches.purgeOnce(in: caches) }
    }

    /// Identifies a server in file names (the same digest the per-server defaults use).
    static func digest(server: String) -> String {
        SHA256.hash(data: Data(server.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func url(_ name: String) -> URL? { directory?.appendingPathComponent(name) }

    /// Runs `work` (given the server's directory) on the writer, in the order the calls were made; a call for the same
    /// `key` that was issued earlier than one that already ran is dropped. Does nothing after `wipe()`.
    @discardableResult
    func perform(_ key: String, _ work: @escaping @Sendable (URL) -> Void) -> Task<Void, Never> {
        guard let directory, !isClosed.withLock({ $0 }) else { return Task {} }
        let writer = writer
        let ticket = writer.nextTicket()
        return Task { await writer.apply(ticket: ticket, key: key) { work(directory) } }
    }

    /// Writes `data` to `url`, creating the directory (called from a `perform` closure).
    static func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The account is gone: the directory is removed, queued writes are dropped and nothing is written again.
    func wipe() async {
        isClosed.withLock { $0 = true }
        guard let directory else { return }
        await writer.wipe(ticket: writer.nextTicket(), directory: directory)
    }

    /// Resolves once every write issued so far has run (tests).
    func settled() async { await writer.settled() }

    /// How many writes (and wipes) were issued through this cache's writer so far (tests).
    var writesIssued: Int { writer.issued }

    /// Removes the directory at once and leaves the cache usable (`-HermesResetState`, before any model reads it).
    func resetNow() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The serial writer of one server directory. Callers take a ticket when they issue a write; a write whose ticket is
/// older than one already applied to the same key, or than the last wipe, is dropped.
actor ServerCacheWriter {
    private static let writers = Mutex<[String: ServerCacheWriter]>([:])

    /// The writer of `directory`: every cache object of one server shares it, so their writes stay ordered.
    static func shared(for directory: URL?) -> ServerCacheWriter {
        guard let path = directory?.path else { return ServerCacheWriter() }
        return writers.withLock { writers in
            if let known = writers[path] { return known }
            let created = ServerCacheWriter()
            writers[path] = created
            return created
        }
    }

    private let tickets = Mutex(0)
    private var latest: [String: Int] = [:]
    private var floor = 0
    private var finished = 0

    nonisolated func nextTicket() -> Int {
        tickets.withLock { value in
            value += 1
            return value
        }
    }

    /// How many operations were issued so far (applied, superseded or dropped alike).
    nonisolated var issued: Int { tickets.withLock { $0 } }

    func apply(ticket: Int, key: String, work: @Sendable () -> Void) {
        defer { finished += 1 }
        guard ticket > floor, ticket > latest[key, default: 0] else { return }
        latest[key] = ticket
        work()
    }

    func wipe(ticket: Int, directory: URL) {
        defer { finished += 1 }
        guard ticket > floor else { return }
        floor = ticket
        latest.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Returns once every operation issued before the call has run (or been dropped).
    func settled() async {
        let target = issued
        while finished < target { try? await Task.sleep(for: .milliseconds(2)) }
    }
}

/// The places earlier versions kept these files (one directory per kind, keyed by the server digest): the current
/// server's files are moved into its directory, and what is left is deleted once per launch.
nonisolated private enum LegacyCaches {
    private static let purged = Mutex(false)
    private static let folders = ["ChatPreviews", "Projects", "ListSnapshots", "AgentLooks"]

    static func migrate(digest: String, from caches: URL, to directory: URL) {
        let fileManager = FileManager.default
        let moves = [
            ("ChatPreviews/\(digest).json", "Previews.json"), ("Projects/\(digest).json", "Projects.json"),
            ("ListSnapshots/Chats-\(digest).json", "Chats.json"), ("ListSnapshots/Schedules-\(digest).json", "Schedules.json"),
            ("AgentLooks/\(digest)", "AgentLooks"),
        ]
        for (old, new) in moves {
            let source = caches.appendingPathComponent(old)
            let target = directory.appendingPathComponent(new)
            guard fileManager.fileExists(atPath: source.path), !fileManager.fileExists(atPath: target.path) else { continue }
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try? fileManager.moveItem(at: source, to: target)
        }
    }

    static func purgeOnce(in caches: URL) {
        guard !purged.withLock({ let was = $0; $0 = true; return was }) else { return }
        Task.detached(priority: .utility) {
            for folder in folders { try? FileManager.default.removeItem(at: caches.appendingPathComponent(folder, isDirectory: true)) }
        }
    }
}
