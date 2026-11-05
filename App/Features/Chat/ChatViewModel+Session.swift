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

    /// Deletes the session; `true` when it is gone and the screen should close.
    func delete() async -> Bool {
        guard let stored = storedSessionID else { return false }
        do {
            try await dashboard.deleteSession(sessionID: stored, profile: target.profile)
            context.pins.forget(SessionKey(id: stored, profile: target.profile))
            return true
        } catch {
            errorMessage = "Delete failed. \(ErrorText.describe(error))"
            return false
        }
    }
}
