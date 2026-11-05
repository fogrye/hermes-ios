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
            errorMessage = "Rename failed. \(ChatErrorText.describe(error))"
        }
    }

    /// Local first (see `LocalPinStore`): the chat is pinned or unpinned at once, the server request is best effort and
    /// its failure is neither shown nor undone.
    func togglePinned() async {
        guard let stored = storedSessionID else { return }
        let pinned = !isPinned
        isPinned = pinned
        if let pinStore {
            await pinStore.setPinned(pinned, id: stored, profile: target.profile, syncingWith: dashboard)
        } else {
            try? await dashboard.setPinned(pinned, sessionID: stored, profile: target.profile)
        }
    }

    /// Deletes the session; `true` when it is gone and the screen should close.
    func delete() async -> Bool {
        guard let stored = storedSessionID else { return false }
        do {
            try await dashboard.deleteSession(sessionID: stored, profile: target.profile)
            pinStore?.forget(id: stored)
            return true
        } catch {
            errorMessage = "Delete failed. \(ChatErrorText.describe(error))"
            return false
        }
    }
}

/// User-facing text for transport errors.
enum ChatErrorText {
    nonisolated static func describe(_ error: any Error) -> String {
        switch error {
        case let error as GatewayError:
            switch error {
            case .notConnected, .closed: return "Not connected to Hermes."
            case .timeout: return "Hermes didn't respond in time."
            case let .rpc(_, message): return message
            case .decoding: return "Hermes sent an unexpected response."
            }
        case let error as DashboardError:
            switch error {
            case let .http(_, detail): return detail ?? "The request failed."
            case .unreachable: return "Hermes can't be reached."
            case .notFound: return "That session no longer exists."
            case .decoding: return "Hermes sent an unexpected response."
            case let .conflict(message), let .transcriptionUnavailable(message): return message
            }
        case let error as AuthError where error == .sessionExpired:
            return "Your session expired. Sign in again."
        default:
            return "Something went wrong."
        }
    }
}
