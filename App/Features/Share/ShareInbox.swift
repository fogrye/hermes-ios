import Foundation
import HermesCore
import HermesShare

/// Takes over what the Share extension left in the App Group. A share is claimed once (a rename out of `Pending`), is
/// opened as a chat, and its text and files go to that chat's composer the moment the chat screen's model is made.
@MainActor
final class ShareInbox {
    /// What a chat's composer starts with.
    struct Prefill {
        struct File {
            var url: URL
            var filename: String
        }

        var shareID: String
        var text: String
        var files: [File]
        /// "Send" in the sheet: the message goes out as soon as the files are loaded.
        var autoSend: Bool
    }

    private let store: ShareImportStore?
    /// The gateway the signed-in account uses: shares made for another one are not taken over.
    private let serverID: String
    private var prefills: [String: Prefill] = [:]
    /// `ChatTarget.newChat` instances of shares start high so they never equal the ones `/new` counts up from.
    private var nextInstance = 1_000_000

    init(store: ShareImportStore?, serverID: String) {
        self.store = store
        self.serverID = serverID
    }

    /// Takes the share `id` over, or the oldest waiting one when `id` is `nil` (the app was opened by hand while a share
    /// waited). Reads the folder off the main actor. A share stamped for another gateway than this account's is not
    /// taken (see `ShareImportStore.claim(id:forServer:)`).
    func claim(id: String?) async -> ClaimedShare? {
        guard let store else { return nil }
        let serverID = serverID
        return await Task.detached(priority: .userInitiated) { store.claim(id: id, forServer: serverID) }.value
    }

    /// Remembers what the chat that opens as `target` starts with; its model takes it (`take`).
    func register(_ share: ClaimedShare, for target: ChatTarget) {
        let manifest = share.manifest
        prefills[target.id] = Prefill(
            shareID: manifest.id, text: manifest.text,
            files: manifest.attachments.map { .init(url: share.url(of: $0), filename: $0.filename) },
            autoSend: manifest.autoSend
        )
    }

    /// The share waiting for this chat, once.
    func take(for target: ChatTarget) -> Prefill? {
        prefills.removeValue(forKey: target.id)
    }

    func newChatInstance() -> Int {
        nextInstance += 1
        return nextInstance
    }

    /// The share's files are in memory (or given up on): they go.
    func finish(_ shareID: String) {
        guard let store else { return }
        Task.detached(priority: .utility) { store.finish(id: shareID) }
    }

    /// Shares nobody opened for days and claims the app was killed in the middle of.
    func purgeStale() {
        guard let store else { return }
        Task.detached(priority: .utility) { store.purge() }
    }
}

extension AppSession {
    /// The chat a share is for: an existing chat (resolved like a link's chat) or a new chat with the chosen agent.
    func shareTarget(for destination: ShareDestination) async -> ChatTarget {
        if let sessionID = destination.sessionID {
            return await chatTarget(storedID: sessionID, profile: destination.profile)
        }
        return .newChat(profile: ProfileScope.normalized(destination.profile), instance: shareInbox.newChatInstance())
    }
}
