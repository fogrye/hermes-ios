import Foundation
import HermesCore

/// Rename / pin / delete of the stored session.
extension ChatViewModel {
    func rename(to newTitle: String) async {
        guard let stored = storedSessionID else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await dashboard.rename(sessionID: stored, title: trimmed.isEmpty ? nil : trimmed, profile: target.profile)
            title = trimmed.isEmpty ? untitled : trimmed
        } catch {
            errorMessage = "Rename failed. \(ErrorText.describe(error))"
        }
    }

    /// Local first (see `LocalPinStore`): the chat is pinned or unpinned at once, the server request is best effort and
    /// its failure is neither shown nor undone.
    func togglePinned() async {
        guard let stored = storedSessionID else { return }
        let pinned = !isPinned
        isPinned = pinned
        await context.pins.setPinned(pinned, id: stored, profile: target.profile, syncingWith: dashboard)
    }

    /// Hands the chat to the Chats list for deletion: the list offers it back for a few seconds and sends the request when
    /// that window ends (see `UndoWindow`), so nothing is sent from here. `true` when the screen should close.
    func requestDelete() -> Bool {
        guard let stored = storedSessionID else { return false }
        context.deleteSession(SessionKey(id: stored, profile: target.profile))
        return true
    }
}
