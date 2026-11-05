import HermesCore

/// Stored transcripts of recently seen chats, kept in memory for the signed-in session so that re-opening a chat shows
/// its history in the first frame while the server copy is fetched again in the background (stale-while-revalidate).
/// Keyed by (profile, session id): ids are only unique within one profile. Bounded: the least recently used chat is
/// dropped once `capacity` is exceeded.
@MainActor
final class TranscriptCache {
    let capacity: Int
    private var entries: [SessionKey: [RawMessage]] = [:]
    /// Keys, least recently used first.
    private var order: [SessionKey] = []

    init(capacity: Int = 20) {
        self.capacity = max(1, capacity)
    }

    var count: Int { entries.count }

    var isEmpty: Bool { entries.isEmpty }

    func contains(_ key: SessionKey) -> Bool { entries[key] != nil }

    /// The cached rows of `key`; counts as a use.
    func history(for key: SessionKey) -> [RawMessage]? {
        guard let rows = entries[key] else { return nil }
        touch(key)
        return rows
    }

    func store(_ rows: [RawMessage], for key: SessionKey) {
        entries[key] = rows
        touch(key)
        while order.count > capacity {
            entries[order.removeFirst()] = nil
        }
    }

    func remove(_ key: SessionKey) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
    }

    private func touch(_ key: SessionKey) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
