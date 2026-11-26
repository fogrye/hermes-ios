import Foundation
import HermesCore
import Observation

/// What a chat keeps while it follows its title in the Chats list (`ChatViewModel+ListTitle`).
struct ListTitleFollow {
    var isFollowing = false
    /// The list's title the last time the list was looked at (`nil` outer: the list does not hold the chat).
    var seen: String??
}

/// A rename made on another device reaches the open chat's header through the Chats list: the list refetches when the
/// store changes (`sessions.changed`), and its row for this chat is what this reads. Only a change of the list's own title
/// counts, so a rename made here (the list still holds the old title until its refetch) is never taken back.
extension ChatViewModel {
    /// The list's title for this chat: `nil` when the list does not hold the chat, `.some(nil)` when the row has no title.
    private func titleInList() -> String?? {
        guard let key = cacheKey else { return nil }
        return context.knownSession(key).map(\.title)
    }

    func startFollowingListTitle() {
        listTitle.isFollowing = true
        listTitle.seen = titleInList()
        watchListTitle()
    }

    func stopFollowingListTitle() {
        listTitle.isFollowing = false
    }

    /// Observation fires once, before the change: read again on the next turn of the main actor and watch again.
    private func watchListTitle() {
        guard listTitle.isFollowing else { return }
        withObservationTracking {
            _ = titleInList()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.listTitleMayHaveChanged()
            }
        }
    }

    private func listTitleMayHaveChanged() {
        guard listTitle.isFollowing else { return }
        defer { watchListTitle() }
        let current = titleInList()
        guard let row = current, listTitle.seen != current else { return }
        listTitle.seen = current
        let trimmed = row?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let adopted = trimmed.isEmpty ? untitled : trimmed
        if title != adopted { title = adopted }
    }
}
