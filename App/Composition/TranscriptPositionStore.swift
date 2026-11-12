import Foundation
import HermesCore

/// Where a reader left a transcript, in terms that survive a relaunch, a reconcile with the server and a change of type
/// size: rows by their stable identity (never an offset into the content, whose rows above are only estimated), and the
/// top of the row relative to the top of what the reader sees.
///
/// `anchors` holds the row at the top of the screen and the stable rows before it, nearest first (`depth` of them): the first
/// that is still in the transcript when it is opened again is the one the view is put back on, so a row that went away (a
/// regenerated reply, an undone turn) falls back to the nearest earlier one. Empty `anchors` means the reader was at the
/// end: the next open lands there, as ever. `lastID` is the newest stable row at the time, to tell whether anything arrived
/// below since.
nonisolated struct TranscriptPosition: Codable, Equatable, Sendable {
    struct Anchor: Codable, Equatable, Sendable {
        var id: String
        /// Where the row's top is, relative to the top of what the reader sees; negative: the row starts above it.
        var offset: Double
        /// The row's height then: a row that is shorter when the place is restored keeps part of itself on screen
        /// (`TranscriptRestore.place`); `nil` in a place saved before heights were kept.
        var height: Double?
    }

    /// How many rows are kept (the one at the top of the screen and the stable ones before it).
    static let depth = 8

    var anchors: [Anchor]
    var lastID: String?

    var isAtEnd: Bool { anchors.isEmpty }

    static func end(lastID: String? = nil) -> Self { Self(anchors: [], lastID: lastID) }
}

/// The reading position of every chat and group chat the reader has left in the middle, per server: kept in memory for
/// the signed-in session, and on disk (`Positions.json` of the server's cache directory, written coalesced by the server's
/// writer, off the main actor) so that it survives a relaunch. Keys are `key(_:)` / `key(room:)`. A position at the end is
/// not kept (opening goes there anyway). Bounded to the `limit` most recently saved; wiped with the server's directory.
@MainActor
final class TranscriptPositionStore {
    nonisolated static let limit = 200

    nonisolated struct Saved: Codable, Equatable, Sendable {
        var key: String
        var position: TranscriptPosition
        var savedAt: Date
    }

    private var entries: [String: Saved] = [:]
    private let persistence: ListSnapshotPersistence<[Saved]>?
    private let saveDelay: Duration
    private let now: () -> Date
    private var saveTask: Task<Void, Never>?

    init(
        persistence: ListSnapshotPersistence<[Saved]>? = nil, saveDelay: Duration = .seconds(1), now: @escaping () -> Date = Date.init
    ) {
        self.persistence = persistence
        self.saveDelay = saveDelay
        self.now = now
        for saved in persistence?.load() ?? [] { entries[saved.key] = saved }
    }

    nonisolated static func key(_ chat: SessionKey) -> String { "chat:" + chat.storageKey }

    nonisolated static func key(room id: String) -> String { "room:" + id }

    var count: Int { entries.count }

    var isEmpty: Bool { entries.isEmpty }

    func position(for key: String) -> TranscriptPosition? { entries[key]?.position }

    /// Remembers where the reader is. `nil` and a position at the end forget it: the next open lands at the end.
    func save(_ position: TranscriptPosition?, for key: String) {
        guard let position, !position.isAtEnd else {
            forget(key)
            return
        }
        guard entries[key]?.position != position else { return }
        entries[key] = Saved(key: key, position: position, savedAt: now())
        persistSoon()
    }

    func forget(_ key: String) {
        guard entries.removeValue(forKey: key) != nil else { return }
        persistSoon()
    }

    /// The agent is gone: so are the positions in its chats.
    func forget(profile: String) {
        let scope = ProfileScope.normalized(profile) ?? ""
        guard !scope.isEmpty else { return }
        let prefix = "chat:\(scope)/"
        let doomed = entries.keys.filter { $0.hasPrefix(prefix) }
        guard !doomed.isEmpty else { return }
        doomed.forEach { entries[$0] = nil }
        persistSoon()
    }

    /// The account is gone (or the reader cleared the cache): nothing is kept, in memory or on disk.
    func removeAll() {
        entries.removeAll()
        saveTask?.cancel()
        saveTask = nil
        persistence?.erase()
    }

    /// Writes the positions a moment after the last change. The snapshot is taken on the main actor; the writer encodes it.
    private func persistSoon() {
        guard let persistence, saveTask == nil else { return }
        saveTask = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled, let self else { return }
            saveTask = nil
            let kept = Self.bounded(Array(entries.values))
            if kept.count != entries.count { entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0) }) }
            persistence.save(kept)
        }
    }

    /// The `limit` most recently saved positions, in a stable order.
    nonisolated static func bounded(_ entries: [Saved]) -> [Saved] {
        let newest = entries.sorted { ($0.savedAt, $1.key) > ($1.savedAt, $0.key) }
        return Array(newest.prefix(limit))
    }
}
