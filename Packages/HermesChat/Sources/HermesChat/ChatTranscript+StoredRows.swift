import Foundation

extension ChatTranscript {
    static func rowNumber(of itemID: String) -> Int? {
        itemID.hasPrefix("row-") ? Int(itemID.dropFirst(4)) : nil
    }

    /// The user rows of a stored history, for matching local messages against: text, time, and whether it is a steer row (which
    /// carries every steer taken at its boundary, joined by newlines).
    static func storedUsers(in items: [TranscriptItem]) -> [(text: String, timestamp: Date?, isSteer: Bool)] {
        items.compactMap { item in
            guard case let .user(message) = item else { return nil }
            return (message.text, message.timestamp, message.delivery == .steered)
        }
    }

    /// The stored row a local message became: the same text, not older than the message minus a clock-skew allowance. A steer
    /// also matches the steer row that carries its text among others (that row stays for the next steer: `consumes` is false).
    static func storedMatch(
        of message: UserMessage, sentAt: Date, among stored: [(text: String, timestamp: Date?, isSteer: Bool)], skew: TimeInterval
    ) -> (index: Int, consumes: Bool)? {
        let earliest = sentAt.addingTimeInterval(-skew)
        for (index, row) in stored.enumerated() where (row.timestamp ?? .distantFuture) >= earliest {
            if row.text == message.text { return (index, true) }
            if message.delivery.isSteer, row.isSteer, SteerMarker.carries(row.text, message.text) { return (index, false) }
        }
        return nil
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
