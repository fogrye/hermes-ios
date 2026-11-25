import CryptoKit
import Foundation
import HermesChat
import HermesCore

/// What one chat's file holds: the transcript items as the history projection made them (not the stored rows, which would
/// be projected again on every open), newest last. Versioned: a file of another version, or one that does not decode, is
/// dropped like a missing one.
nonisolated struct TranscriptFile: Codable, Sendable {
    var version: Int
    var profile: String
    var id: String
    var items: [TranscriptItem]
}

/// One chat on disk: which file, when it was last opened (what the eviction orders by), whether it is pinned (pinned chats
/// stay beyond the bound), and what the chat list said about the chat when the copy was fetched (a different answer later
/// means the copy is out of date).
nonisolated struct TranscriptIndexEntry: Codable, Equatable, Sendable {
    var key: SessionKey
    var file: String
    var items: Int
    var openedAt: Date
    var pinned: Bool
    var lastActive: Date?
    var messageCount: Int?
}

/// `TranscriptIndex.json`: the chats that have a file. Small; read once when the session starts.
nonisolated struct TranscriptIndex: Codable, Sendable {
    var version: Int
    var entries: [TranscriptIndexEntry]
}

/// The persistent half of `TranscriptCache`: one file per chat in `Transcripts/` of the server's cache directory, and an
/// index. Everything is written by the server's serial writer (`ServerCache.perform`), off the main actor and in order,
/// atomically; a sign-out wipes the directory with the rest. Reads of a single chat are synchronous (`load`): the file is
/// bounded (`maxItems`, `maxChatBytes`), so opening a chat from it is a few milliseconds.
///
/// Bounds: the newest `maxItems` items of a chat, fewer when the encoded file would pass `maxChatBytes`; the `maxChats` chats
/// opened last plus up to `maxPinned` pinned ones (`TranscriptCache` decides which); `maxTotalBytes` of files in all, the
/// least recently opened going first (`prune`).
nonisolated struct TranscriptDisk: Sendable {
    /// 2: a steer row of the stored history is its text without the marker the model got it in, and carries `.steered`.
    /// 3: a reply of a stopped turn carries `isStopped` (a file of 2 has none, or a "Stopped" notice of its own).
    static let version = 3
    static let folder = "Transcripts"
    static let indexName = "TranscriptIndex"
    static let maxChats = 50
    static let maxPinned = 30
    static let maxItems = 800
    static let minItems = 20
    static let maxChatBytes = 1_500_000
    static let maxTotalBytes = 40_000_000

    let cache: ServerCache
    private var index: ListSnapshotPersistence<TranscriptIndex> { ListSnapshotPersistence(name: Self.indexName, cache: cache) }

    init(cache: ServerCache) {
        self.cache = cache
    }

    /// The file of a chat: a digest of its key, so no id or title is in a name.
    static func file(for key: SessionKey) -> String {
        SHA256.hash(data: Data(key.storageKey.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private var folderURL: URL? { cache.url(Self.folder) }

    // MARK: Reading

    /// The chats that have a file, as the last launch left them. An index of another version reads as none.
    func loadIndex() -> [TranscriptIndexEntry] {
        guard let stored = index.load(), stored.version == Self.version else { return [] }
        return stored.entries
    }

    /// The items of `entry`'s file; `nil` when it is missing, unreadable, of another version or another chat.
    func load(_ entry: TranscriptIndexEntry) -> [TranscriptItem]? {
        guard let url = folderURL?.appendingPathComponent(entry.file), let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(TranscriptFile.self, from: data),
              file.version == Self.version, file.id == entry.key.id, file.profile == entry.key.profile
        else { return nil }
        return Self.stored(file.items)
    }

    /// How much disk the transcripts use now (counted off the main actor).
    func size() async -> Int {
        guard let folder = folderURL else { return 0 }
        let indexURL = cache.url("\(Self.indexName).json")
        return await Task.detached(priority: .utility) {
            Self.bytes(in: folder) + ((try? indexURL?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }.value
    }

    private static func bytes(in folder: URL) -> Int {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Writing

    /// What a file may hold of `items`: what the server holds. A message that is still sending, queued, being taken into a
    /// running turn or failed exists on this device alone and must not come back as a stale pending row when the chat is
    /// opened again.
    static func stored(_ items: [TranscriptItem]) -> [TranscriptItem] {
        items.filter { item in
            guard case let .user(message) = item else { return true }
            return message.delivery.isStored
        }
    }

    /// The newest items of a chat as its file holds them: at most `maxItems`, fewer while the encoding is over `maxChatBytes`.
    static func encode(_ items: [TranscriptItem], for key: SessionKey) -> Data? {
        var tail = stored(items).suffix(maxItems)
        let encoder = JSONEncoder()
        while true {
            let file = TranscriptFile(version: version, profile: key.profile, id: key.id, items: Array(tail))
            guard let data = try? encoder.encode(file) else { return nil }
            if data.count <= maxChatBytes || tail.count <= minItems { return data }
            tail = tail.suffix(max(minItems, tail.count * 3 / 4))
        }
    }

    /// Queues the chat's file. A later write of the same chat supersedes an earlier one that has not run.
    @discardableResult
    func write(_ items: [TranscriptItem], for key: SessionKey, file: String) -> Task<Void, Never> {
        cache.perform("transcript-\(file)") { directory in
            guard let data = Self.encode(items, for: key) else { return }
            ServerCache.write(data, to: directory.appendingPathComponent(Self.folder).appendingPathComponent(file))
        }
    }

    @discardableResult
    func delete(file: String) -> Task<Void, Never> {
        cache.perform("transcript-\(file)") { directory in
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.folder).appendingPathComponent(file))
        }
    }

    @discardableResult
    func saveIndex(_ entries: [TranscriptIndexEntry]) -> Task<Void, Never> {
        index.save(TranscriptIndex(version: Self.version, entries: entries))
    }

    /// Every transcript and the index (the reader cleared the cache). A write queued before it never lands after it.
    @discardableResult
    func eraseAll() -> Task<Void, Never> {
        cache.perform("transcripts.erase") { directory in
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.folder))
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(Self.indexName).json"))
        }
    }

    /// Keeps the files under `limit` bytes: `order` lists the chats' files, the one to lose first at the front.
    @discardableResult
    func prune(order: [String], limit: Int = Self.maxTotalBytes) -> Task<Void, Never> {
        cache.perform("transcripts.prune") { directory in
            let folder = directory.appendingPathComponent(Self.folder)
            var sizes: [String: Int] = [:]
            for file in order {
                sizes[file] = (try? folder.appendingPathComponent(file).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
            var total = sizes.values.reduce(0, +)
            for file in order where total > limit {
                total -= sizes[file] ?? 0
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
            }
        }
    }

    /// Deletes the files nothing refers to (a crash between a file and its index, an index of another version), once per
    /// launch, before anything of this launch is written.
    @discardableResult
    func sweep(keeping files: Set<String>) -> Task<Void, Never> {
        cache.perform("transcripts.sweep") { directory in
            let folder = directory.appendingPathComponent(Self.folder)
            let present = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in present where !files.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }
}
