import Foundation

extension ChatTranscript {
    /// A local user message as the matching against stored rows sees it.
    struct LocalUser {
        var id: String
        var text: String
        var timestamp: Date?
        var isSteer: Bool
    }

    /// The local user messages among `candidates` that the stored `projected` items do not hold, and that therefore stay.
    func localMessagesKept(among candidates: ArraySlice<TranscriptItem>, against projected: [TranscriptItem]) -> [TranscriptItem] {
        var historyUsers = Self.storedUsers(in: projected)
        let skew: TimeInterval = 300
        return candidates.filter { item in
            // A row of the stored history (`row-N`, a steer row too) is not a local message: the new history has the final word.
            guard case let .user(message) = item, !message.id.hasPrefix("row-"), message.delivery != .sent else { return false }
            // Never submitted (the outbox): nothing the server stored can be it, not even a row with the same text.
            if message.delivery == .waiting { return true }
            guard !message.text.isEmpty, let sentAt = message.timestamp else { return true }
            guard let match = Self.storedMatch(of: message, sentAt: sentAt, among: historyUsers, skew: skew) else {
                let earliest = sentAt.addingTimeInterval(-skew)
                return !historyUsers.contains {
                    !$0.isSteer && ($0.timestamp ?? .distantFuture) >= earliest && Self.isMerged(message, into: $0.text)
                }
            }
            if match.consumes { historyUsers.remove(at: match.index) }
            return false
        }
    }

    /// The ids of this device's bubbles (of those no stored row has matched) that the server merged into `stored`.
    static func bubbles(
        mergedInto stored: UserMessage, among items: [TranscriptItem], unmatched: [LocalUser], skew: TimeInterval
    ) -> [String] {
        let storedAt = stored.timestamp ?? .distantFuture
        return items.compactMap { item in
            guard case let .user(own) = item, unmatched.contains(where: { $0.id == own.id }),
                  storedAt >= (own.timestamp ?? .distantPast).addingTimeInterval(-skew),
                  isMerged(own, into: stored.text) else { return nil }
            return own.id
        }
    }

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

    /// Whether the stored row holds `message` joined with others: the server can merge messages that reach a busy chat
    /// together into one row, "first\n\nsecond" (seen on Hermes 1.1.2). Only a message that left this device and was not
    /// refused can be in one, as whole paragraphs, and not a steer (those have rows of their own).
    static func isMerged(_ message: UserMessage, into text: String) -> Bool {
        switch message.delivery {
        case .waiting, .failed: return false
        default: break
        }
        guard !message.delivery.isSteer, !message.text.isEmpty, text != message.text else { return false }
        return "\n\n\(text)\n\n".contains("\n\n\(message.text)\n\n")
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
