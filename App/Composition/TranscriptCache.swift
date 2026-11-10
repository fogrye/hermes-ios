import Foundation
import HermesChat
import HermesCore

/// A cached chat: the rows as the server sent them and their transcript items, projected off the main actor when the
/// copy was fetched, so that opening the chat only merges them.
nonisolated struct StoredTranscript: Sendable {
    var rows: [RawMessage]
    var projection: ProjectedHistory
}

/// Stored transcripts of recently seen chats, kept in memory for the signed-in session so that re-opening a chat shows
/// its history in the first frame while the server copy is fetched again in the background (stale-while-revalidate).
/// Keyed by (profile, session id): ids are only unique within one profile. Bounded twice: the least recently used chat
/// is dropped once `capacity` chats or `rowBudget` rows in total are exceeded (the newest chat always stays).
@MainActor
final class TranscriptCache {
    /// What the chat list last said about a session; a different answer means the cached copy is out of date.
    private struct Stamp: Equatable {
        var lastActive: Date?
        var messageCount: Int
    }

    let capacity: Int
    let rowBudget: Int
    /// The last message of every stored chat, for the chat list's rows (kept past eviction, see `ChatPreviewStore`).
    let previews: ChatPreviewStore
    private var entries: [SessionKey: StoredTranscript] = [:]
    /// Keys, least recently used first.
    private var order: [SessionKey] = []
    private var stamps: [SessionKey: Stamp] = [:]
    /// The stamp each chat's preview was read at (what gets persisted next to it).
    private var previewStamps: [SessionKey: Stamp] = [:]
    /// Chats whose preview was set by a finished turn and awaits the stamp of the list that follows it.
    private var adopting: Set<SessionKey> = []
    private let persistence: ListSnapshotPersistence<[PersistedPreview]>?
    private var saveTask: Task<Void, Never>?
    private let saveDelay: Duration

    /// `persistence` keeps the previews between launches: they are read here, so the first list a launch fetches already
    /// has them, and the stamps they were read at make `sessionsListed` report the chats that changed since.
    init(
        capacity: Int = 20,
        rowBudget: Int = 4_000,
        previews: ChatPreviewStore = ChatPreviewStore(),
        persistence: ListSnapshotPersistence<[PersistedPreview]>? = nil,
        saveDelay: Duration = .seconds(1)
    ) {
        self.capacity = max(1, capacity)
        self.rowBudget = max(1, rowBudget)
        self.previews = previews
        self.persistence = persistence
        self.saveDelay = saveDelay
        for saved in persistence?.load() ?? [] {
            let stamp = Stamp(lastActive: saved.lastActive, messageCount: saved.messageCount)
            previews.seed(ChatPreview(text: saved.text, fromUser: saved.fromUser), for: saved.key)
            stamps[saved.key] = stamp
            previewStamps[saved.key] = stamp
        }
        previews.didChange = { [weak self] in self?.persistSoon() }
    }

    func contains(_ key: SessionKey) -> Bool { entries[key] != nil }

    /// The cached copy of `key`; counts as a use.
    func history(for key: SessionKey) -> StoredTranscript? {
        guard let stored = entries[key] else { return nil }
        touch(key)
        return stored
    }

    func store(_ rows: [RawMessage], projection: ProjectedHistory, for key: SessionKey) {
        entries[key] = StoredTranscript(rows: rows, projection: projection)
        previewStamps[key] = stamps[key]
        previews.set(ChatPreview.lastMessage(in: projection.items), for: key)
        persistSoon()
        touch(key)
        var total = entries.values.reduce(0) { $0 + $1.rows.count }
        while order.count > 1, order.count > capacity || total > rowBudget {
            let evicted = order.removeFirst()
            total -= entries.removeValue(forKey: evicted)?.rows.count ?? 0
        }
    }

    /// A turn finished in an open chat: its last message is what the chat's row quotes now (before the list is fetched
    /// again, so the row is right when the list comes back into view). The list's next answer for the chat is taken as
    /// the state this preview belongs to instead of dropping it as a change.
    func noteLastMessage(_ preview: ChatPreview?, for key: SessionKey) {
        guard let preview else { return }
        previewStamps[key] = nil
        adopting.insert(key)
        previews.set(preview, for: key)
    }

    func remove(_ key: SessionKey) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    /// The agent is gone: nothing of its chats is kept.
    func remove(profile: String) {
        let doomed = order.filter { $0.profile == (ProfileScope.normalized(profile) ?? "") }
        doomed.forEach(remove)
        stamps = stamps.filter { $0.key.profile != (ProfileScope.normalized(profile) ?? "") }
        previewStamps = previewStamps.filter { $0.key.profile != (ProfileScope.normalized(profile) ?? "") }
        adopting = adopting.filter { $0.profile != (ProfileScope.normalized(profile) ?? "") }
        previews.remove(profile: profile)
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
        stamps.removeAll()
        previewStamps.removeAll()
        adopting.removeAll()
        previews.removeAll()  // notifies `didChange`, which schedules a save of nothing: cancelled next
        saveTask?.cancel()
        saveTask = nil
        persistence?.erase()
    }

    /// Writes the previews (with the stamps they were read at) a moment after the last change. The snapshot is taken on
    /// the main actor; the writer encodes and writes it.
    private func persistSoon() {
        guard let persistence, saveTask == nil else { return }
        saveTask = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled, let self else { return }
            saveTask = nil
            let entries = previews.previews.compactMap { key, preview in
                previewStamps[key].map {
                    PersistedPreview(
                        key: key, text: preview.text, fromUser: preview.fromUser, lastActive: $0.lastActive, messageCount: $0.messageCount
                    )
                }
            }
            persistence.save(PersistedPreview.bounded(entries))
        }
    }

    /// The chat list was fetched: a cached chat whose activity changed since the previous list is dropped, so it is
    /// fetched again instead of opening with an old copy. Returns the chats whose activity changed.
    @discardableResult
    func sessionsListed(_ sessions: [SessionSummary]) -> Set<SessionKey> {
        var changed: Set<SessionKey> = []
        for session in sessions {
            let key = session.key
            let stamp = Stamp(lastActive: session.lastActive, messageCount: session.messageCount)
            let known = stamps[key]
            stamps[key] = stamp
            let adopted = adopting.remove(key) != nil
            if adopted {
                previewStamps[key] = stamp
                persistSoon()
            }
            if let known, known != stamp {
                remove(key)
                if !adopted { changed.insert(key) }
            }
        }
        return changed
    }

    private func touch(_ key: SessionKey) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
