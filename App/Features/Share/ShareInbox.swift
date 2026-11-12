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
    /// Puts back what an earlier launch claimed and never sent; claims wait for it.
    private var recovery: Task<Void, Never>?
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
        await recovery?.value
        return await Task.detached(priority: .userInitiated) { store.claim(id: id, forServer: serverID) }.value
    }

    /// Remembers what the screen that opens as `opening` starts with; its model takes it (`take`).
    func register(_ share: ClaimedShare, for opening: ShareOpening) {
        let manifest = share.manifest
        prefills[opening.key] = Prefill(
            shareID: manifest.id, text: manifest.text,
            files: manifest.attachments.map { .init(url: share.url(of: $0), filename: $0.filename) },
            autoSend: manifest.autoSend
        )
    }

    /// The share waiting for this chat, once.
    func take(for target: ChatTarget) -> Prefill? {
        prefills.removeValue(forKey: ShareOpening.key(of: target))
    }

    /// The share waiting for this group chat, once.
    func take(forRoom roomID: String) -> Prefill? {
        prefills.removeValue(forKey: ShareOpening.key(ofRoom: roomID))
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
        recovery = Task.detached(priority: .utility) {
            store.restoreClaimed()
            store.purge()
        }
    }
}

/// Where a share opens: a chat on the Chats tab, or a Bot Chat or a group chat on the Bots tab.
enum ShareOpening: Equatable {
    case chat(ChatTarget)
    case botChat(ChatTarget)
    case room(HostedRoom)

    /// What the screen's model asks for to find its share.
    var key: String {
        switch self {
        case let .chat(target), let .botChat(target): Self.key(of: target)
        case let .room(room): Self.key(ofRoom: room.roomID)
        }
    }

    static func key(of target: ChatTarget) -> String { target.id }
    static func key(ofRoom roomID: String) -> String { "room:" + roomID }
}

extension AppSession {
    /// Where a share is for: an existing chat (resolved like a link's chat), a new chat with the chosen agent, the
    /// agent's Bot Chat or a group chat. A Bot Chat whose agent is gone, or a group chat that no longer exists, falls back
    /// to a new chat with the default agent, so the text and the files are not lost.
    func shareOpening(for destination: ShareDestination) async -> ShareOpening {
        switch destination.kind {
        case let .chat(sessionID):
            return .chat(await chatTarget(storedID: sessionID, profile: destination.profile))
        case .newChat:
            return .chat(newShareChat(profile: destination.profile))
        case .botChat:
            let profile = ProfileScope.normalized(destination.profile)
            func agent() -> BotProfile? { bots.bots.first { ProfileScope.normalized($0.name) == profile } }
            if agent() == nil { await bots.loadIfNeeded() }
            guard let bot = agent() else { return .chat(newShareChat(profile: nil)) }
            return .botChat(.bot(bot))
        case let .room(roomID):
            guard let room = await hostedRoom(id: roomID) else { return .chat(newShareChat(profile: nil)) }
            return .room(room)
        }
    }

    private func newShareChat(profile: String?) -> ChatTarget {
        .newChat(profile: ProfileScope.normalized(profile), instance: shareInbox.newChatInstance())
    }

    /// The room as the Bots list knows it, else as the gateway reports it. `nil` only when the gateway says it is gone;
    /// when it cannot be asked the room opens as a stub that its screen fills in.
    private func hostedRoom(id: String) async -> HostedRoom? {
        if let known = rooms?.rooms.first(where: { $0.id == id }) { return known.room }
        guard let service = roomsEnvironment?.service else { return nil }
        do {
            return try await service.roomState(id: id).room
        } catch {
            return RoomFailure.isGone(error) ? nil : HostedRoom(roomID: id, name: "Group Chat", members: [])
        }
    }
}
