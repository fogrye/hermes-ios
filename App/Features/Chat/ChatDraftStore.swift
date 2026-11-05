import Foundation

/// In-memory drafts of the chats of one signed-in account, so leaving a chat and coming back keeps the half-typed text.
@MainActor
final class ChatDraftStore {
    private var drafts: [String: String] = [:]

    func draft(for key: String) -> String? { drafts[key] }

    /// Saves `text`; an empty draft clears the entry.
    func save(_ text: String, for key: String) {
        if text.isEmpty {
            drafts[key] = nil
        } else {
            drafts[key] = text
        }
    }
}

extension ChatTarget {
    nonisolated static func draftKey(forStoredID id: String) -> String { "session:\(id)" }

    /// Stable key of the chat's draft; `nil` for a new chat (it has no identity until its first send).
    var draftKey: String? {
        switch self {
        case let .session(summary): Self.draftKey(forStoredID: summary.id)
        case let .bot(bot): "bot:\(bot.name)"
        case .newChat: nil
        }
    }
}
