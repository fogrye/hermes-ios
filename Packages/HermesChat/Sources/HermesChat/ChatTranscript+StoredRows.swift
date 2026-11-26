import Foundation

extension ChatTranscript {
    static func rowNumber(of itemID: String) -> Int? {
        itemID.hasPrefix("row-") ? Int(itemID.dropFirst(4)) : nil
    }

    /// Another client edited or truncated the chat: a stored user message this transcript shows is no longer in the stored
    /// rows. Only the part of the history the rows cover can tell: all of it when `tailIsComplete` (the read returned fewer
    /// rows than it asked for), else from the oldest row read on. Messages with a temporary id are this device's own.
    func holdsUserRowsStoredHistoryLacks(_ history: ProjectedHistory, tailIsComplete: Bool) -> Bool {
        let stored = Set(history.items.compactMap { Self.rowNumber(of: $0.id) })
        guard let oldest = stored.min() else { return false }
        return items.contains { item in
            guard case .user = item, let row = Self.rowNumber(of: item.id) else { return false }
            return (tailIsComplete || row >= oldest) && !stored.contains(row)
        }
    }
}
