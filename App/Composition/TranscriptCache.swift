import HermesCore

/// Stored transcripts of recently seen chats, kept in memory for the signed-in session so that re-opening a chat shows
/// its history in the first frame while the server copy is fetched again in the background (stale-while-revalidate).
/// Bounded: the least recently used chat is dropped once `capacity` is exceeded.
@MainActor
final class TranscriptCache {
    let capacity: Int
    private var entries: [String: [RawMessage]] = [:]
    /// Stored ids, least recently used first.
    private var order: [String] = []

    init(capacity: Int = 20) {
        self.capacity = max(1, capacity)
    }

    var count: Int { entries.count }

    var isEmpty: Bool { entries.isEmpty }

    func contains(_ storedID: String) -> Bool { entries[storedID] != nil }

    /// The cached rows of `storedID`; counts as a use.
    func history(for storedID: String) -> [RawMessage]? {
        guard let rows = entries[storedID] else { return nil }
        touch(storedID)
        return rows
    }

    func store(_ rows: [RawMessage], for storedID: String) {
        entries[storedID] = rows
        touch(storedID)
        while order.count > capacity {
            entries[order.removeFirst()] = nil
        }
    }

    func remove(_ storedID: String) {
        entries[storedID] = nil
        order.removeAll { $0 == storedID }
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
    }

    private func touch(_ storedID: String) {
        order.removeAll { $0 == storedID }
        order.append(storedID)
    }
}
