import CryptoKit
import Foundation
import HermesCore
import HermesShare
import SwiftUI
import UIKit

/// What the share sheet may know: who is signed in, the agents, their Bot Chats, the group chats and the recent chats, as
/// a small file in the App Group (`ShareContextStore`). Nothing secret: the account stays in the Keychain, the sheet
/// never talks to the gateway.
enum ShareContextBuilder {
    static let maxChats = 40
    static let maxBotChats = 40
    static let maxGroupChats = 40

    /// New chats: the default agent first (always, hidden or not, as in the app's New Chat picker), then the other agents
    /// as the Bots tab orders them. Hiding an agent in the Bots tab is a choice about that list only, so hidden agents
    /// stay in the sheet, in the order `NewChatAgentSheet` gives them. Bot Chats are those same agents' own, whether or not
    /// the server has created the conversation yet (the first message creates it): the most recently active first, visible
    /// ones before hidden ones. Group chats are the rooms the Bots tab lists, newest activity
    /// first, each with the faces of its members. Chats are the listed ones (no archived or hidden row, no Bot Chat),
    /// newest first.
    static func build(
        serverName: String?,
        serverID: String? = nil,
        bots: [BotProfile],
        sessions: [SessionSummary],
        rooms: [RoomsViewModel.Row] = [],
        avatarFile: (BotProfile) -> String?,
        now: Date = Date()
    ) -> ShareContext {
        let ordered = NewChatAgentSheet.ordered(bots)
        func agent(_ bot: BotProfile) -> ShareContext.Agent {
            ShareContext.Agent(profile: ProfileScope.normalized(bot.name), title: bot.title, avatarFile: avatarFile(bot))
        }
        let agents = ordered.map(agent)
        let botChats = ordered.sorted { lhs, rhs in
            let (lh, rh) = (lhs.meta?.hidden == true, rhs.meta?.hidden == true)
            if lh != rh { return rh }
            let (la, ra) = (lhs.activity ?? .distantPast, rhs.activity ?? .distantPast)
            if la != ra { return la > ra }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        .prefix(maxBotChats).map(agent)
        let byProfile = Dictionary(ordered.map { (ProfileScope.normalized($0.name) ?? "", $0) }, uniquingKeysWith: { first, _ in first })
        let chats = sessions
            .filter { !$0.archived && !$0.hidden }
            .sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
            .prefix(maxChats)
            .map { session -> ShareContext.Chat in
                let owner = byProfile[ProfileScope.normalized(session.profile) ?? ""]
                let title = [session.title, session.preview].lazy.compactMap { $0 }.map(ChatPreview.friendly)
                    .first { !$0.isEmpty } ?? "New chat"
                return ShareContext.Chat(
                    sessionID: session.id, profile: ProfileScope.normalized(session.profile), title: title,
                    agentTitle: owner?.title, avatarFile: owner.flatMap(avatarFile), lastActive: session.lastActive
                )
            }
        let known = Dictionary(bots.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let groupChats = rooms
            .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
            .prefix(maxGroupChats)
            .map { row -> ShareContext.GroupChat in
                // A member whose bot the list does not hold (hidden bots are held; deleted ones are not) shows its initial.
                let faces = row.room.members.map { member -> ShareContext.GroupChat.Member in
                    let bot = known[member.profile]
                    return .init(title: bot?.title ?? member.displayName ?? member.handle, avatarFile: bot.flatMap(avatarFile))
                }
                let name = row.room.name.isEmpty ? faces.map(\.title).joined(separator: ", ") : row.room.name
                return ShareContext.GroupChat(roomID: row.room.roomID, name: name, members: faces, lastActive: row.lastActivity)
            }
        return ShareContext(
            signedIn: true, serverName: serverName, serverID: serverID, agents: agents, botChats: Array(botChats),
            groupChats: Array(groupChats), chats: Array(chats), updatedAt: now
        )
    }
}

/// Keeps the snapshot current: written when the lists load (coalesced), at once when the app leaves the foreground (the
/// next thing the user does may be sharing into Hermes), and as "signed out" when the account goes. Avatars are drawn
/// once per look and kept as PNGs next to it.
@MainActor
final class ShareContextPublisher {
    private let store: ShareContextStore
    private let serverName: String?
    private let serverID: String?
    private weak var chatList: ChatListViewModel?
    private weak var bots: BotsViewModel?
    private weak var rooms: RoomsViewModel?
    private var avatarFiles: [String: String] = [:]
    private let sleep: Sleep
    /// Avatars rendered for the snapshot being built, not written yet.
    private var newAvatars: [String: Data] = [:]
    /// Snapshot writes run one after the other, off the main actor.
    private var writeChain: Task<Void, Never> = Task {}
    private var scheduled: Task<Void, Never>?
    private var isStopped = false

    init(
        container: ShareContainer,
        serverName: String?,
        serverID: String?,
        chatList: ChatListViewModel,
        bots: BotsViewModel,
        rooms: RoomsViewModel?,
        sleep: @escaping Sleep = Sleeper.real
    ) {
        store = ShareContextStore(container: container)
        self.serverName = serverName
        self.serverID = serverID
        self.chatList = chatList
        self.bots = bots
        self.rooms = rooms
        self.sleep = sleep
        // Agents (and with them every Bot Chat) follow the roster, whichever tab is on screen: the first load, a new,
        // renamed, hidden or re-faced agent. The group chats the sheet offers follow the Bots tab's list.
        bots.onRosterChanged = { [weak self] in self?.schedule() }
        rooms?.onListChanged = { [weak self] in self?.schedule() }
    }

    /// Writes soon, once for any number of calls in the next two seconds.
    func schedule() {
        guard !isStopped, scheduled == nil else { return }
        scheduled = Task { [weak self, sleep] in
            try? await sleep(.seconds(2))
            guard !Task.isCancelled else { return }
            self?.publishNow()
        }
    }

    func publishNow() {
        scheduled?.cancel()
        scheduled = nil
        guard !isStopped, let chatList, let bots else { return }
        // Before the lists answer there is nothing to say yet: what the last launch left is closer to the truth.
        if bots.bots.isEmpty, store.read()?.signedIn == true { return }
        // Group chats come from the Bots tab's list once it has loaded; before that the last launch's stay.
        let listedRooms: [RoomsViewModel.Row]? = rooms.flatMap {
            $0.loadState == .loaded ? ($0.capabilitiesAvailable ? $0.rooms : []) : nil
        }
        var context = ShareContextBuilder.build(
            serverName: serverName, serverID: serverID, bots: bots.bots, sessions: chatList.sessions, rooms: listedRooms ?? [],
            avatarFile: { avatarFile(for: $0, bots: bots) }
        )
        if listedRooms == nil, rooms != nil, let previous = store.read(), previous.signedIn, previous.serverID == serverID {
            context.groupChats = previous.groupChats
        }
        pruneSignatures(keeping: context.avatarFiles)
        let avatars = newAvatars
        newAvatars = [:]
        let store = store
        let previous = writeChain
        writeChain = Task {
            await previous.value
            await Self.write(context, to: store, avatars: avatars)
        }
    }

    /// The session ended; whatever is still scheduled must not write "signed in" again, and a write in flight is waited
    /// for, so the "signed out" snapshot that follows is the last word.
    func stop() async {
        isStopped = true
        scheduled?.cancel()
        scheduled = nil
        await writeChain.value
    }

    // MARK: Avatars

    /// The file of the agent's avatar, named after what it shows (a changed look or picture is a new file). A file that
    /// does not exist yet is rendered here (the renderer needs the main actor) and queued for `publishNow`'s write.
    private func avatarFile(for bot: BotProfile, bots: BotsViewModel) -> String? {
        let snapshot = AgentLookSnapshot(bot)
        let look = AvatarLook(snapshot)
        let image = bots.avatarImage(named: bot.name)
        if look.hasPhoto, image == nil { return nil } // the picture is still on its way: the sheet shows the initial
        let signature = [
            bot.name, snapshot.title, snapshot.color ?? "", snapshot.shape ?? "", snapshot.emoji ?? "", snapshot.custom ? "custom" : "",
            look.hasPhoto ? "photo" : "", bots.avatarDigest(named: bot.name) ?? "",
        ].joined(separator: "|")
        if let cached = avatarFiles[signature] { return cached }
        let digest = SHA256.hash(data: Data(signature.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let fileName = "avatar.\(ProfileScope.normalized(bot.name) ?? "default").\(digest).png"
        if !FileManager.default.fileExists(atPath: store.container.avatars.appendingPathComponent(fileName).path) {
            let renderer = ImageRenderer(content: AvatarView(name: snapshot.title, image: image, look: look, size: 36))
            renderer.scale = 3
            guard let png = renderer.uiImage?.pngData() else { return nil }
            newAvatars[fileName] = png
        }
        avatarFiles[signature] = fileName
        return fileName
    }

    /// Forgets the look signatures whose file the sheet no longer lists.
    private func pruneSignatures(keeping names: Set<String>) {
        avatarFiles = avatarFiles.filter { names.contains($0.value) }
    }

    /// Writes what `publishNow` decided on, off the main actor: the new avatars, then the snapshot that names them, then the
    /// removal of every avatar file the snapshot does not name.
    @concurrent
    private static func write(_ context: ShareContext, to store: ShareContextStore, avatars: [String: Data]) async {
        let directory = store.container.avatars
        let fileManager = FileManager.default
        for (file, png) in avatars {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: directory.appendingPathComponent(file), options: .atomic)
            } catch {
                AppLog.share.error("saving an avatar for the share sheet failed: \(String(describing: error), privacy: .private)")
            }
        }
        do {
            try store.write(context)
        } catch {
            AppLog.share.error("writing the share snapshot failed: \(String(describing: error), privacy: .private)")
        }
        let names = context.avatarFiles
        for stale in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [] where !names.contains(stale) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(stale))
        }
    }

    // MARK: Signed out

    /// Nobody is signed in (the login screen, a session that expired): the sheet says so.
    nonisolated static func writeSignedOut(to container: ShareContainer) {
        do {
            try ShareContextStore(container: container).write(.signedOut())
            try? FileManager.default.removeItem(at: container.avatars)
        } catch {
            AppLog.share.error("writing the signed-out snapshot failed: \(String(describing: error), privacy: .private)")
        }
    }
}
