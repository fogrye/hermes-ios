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

    init(capacity: Int = 20, rowBudget: Int = 4_000, previews: ChatPreviewStore = ChatPreviewStore()) {
        self.capacity = max(1, capacity)
        self.rowBudget = max(1, rowBudget)
        self.previews = previews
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
        previews.set(ChatPreview.lastMessage(in: projection.items), for: key)
        touch(key)
        var total = entries.values.reduce(0) { $0 + $1.rows.count }
        while order.count > 1, order.count > capacity || total > rowBudget {
            let evicted = order.removeFirst()
            total -= entries.removeValue(forKey: evicted)?.rows.count ?? 0
        }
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
        previews.remove(profile: profile)
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
        stamps.removeAll()
        previews.removeAll()
    }

    /// The chat list was fetched: a cached chat whose activity changed since the previous list is dropped, so it is
    /// fetched again instead of opening with an old copy. Returns the chats whose activity changed.
    @discardableResult
    func sessionsListed(_ sessions: [SessionSummary]) -> Set<SessionKey> {
        var changed: Set<SessionKey> = []
        for session in sessions {
            let key = session.key
            let stamp = Stamp(lastActive: session.lastActive, messageCount: session.messageCount)
            if let known = stamps[key], known != stamp {
                remove(key)
                changed.insert(key)
            }
            stamps[key] = stamp
        }
        return changed
    }

    private func touch(_ key: SessionKey) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
