import CryptoKit
import Foundation
import HermesCore
import HermesShare
import SwiftUI
import UIKit

/// What the share sheet may know: who is signed in, the agents and the recent chats, as a small file in the App Group
/// (`ShareContextStore`). Nothing secret: the account stays in the Keychain, the sheet never talks to the gateway.
enum ShareContextBuilder {
    static let maxChats = 40

    /// The default agent first, then pinned agents and the most recently active; hidden agents are not offered. Chats are
    /// the listed ones (no archived or hidden row, no Bot Chat), newest first.
    static func build(
        serverName: String?,
        serverID: String? = nil,
        bots: [BotProfile],
        sessions: [SessionSummary],
        avatarFile: (BotProfile) -> String?,
        now: Date = Date()
    ) -> ShareContext {
        let visible = bots.filter { $0.meta?.hidden != true }
        let ordered = visible.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            let (lp, rp) = (lhs.meta?.pinned == true, rhs.meta?.pinned == true)
            if lp != rp { return lp }
            let (la, ra) = (lhs.activity ?? .distantPast, rhs.activity ?? .distantPast)
            if la != ra { return la > ra }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        let agents = ordered.map {
            ShareContext.Agent(profile: ProfileScope.normalized($0.name), title: $0.title, avatarFile: avatarFile($0))
        }
        let byProfile = Dictionary(ordered.map { (ProfileScope.normalized($0.name) ?? "", $0) }, uniquingKeysWith: { first, _ in first })
        let chats = sessions
            .filter { !$0.archived && !$0.hidden }
            .sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
            .prefix(maxChats)
            .map { session -> ShareContext.Chat in
                let owner = byProfile[ProfileScope.normalized(session.profile) ?? ""]
                let title = [session.title, session.preview].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? "New chat"
                return ShareContext.Chat(
                    sessionID: session.id, profile: ProfileScope.normalized(session.profile), title: title,
                    agentTitle: owner?.title, avatarFile: owner.flatMap(avatarFile), lastActive: session.lastActive
                )
            }
        return ShareContext(signedIn: true, serverName: serverName, serverID: serverID, agents: agents, chats: Array(chats), updatedAt: now)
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
    private var avatarFiles: [String: String] = [:]
    /// Avatars rendered for the snapshot being built, not written yet.
    private var newAvatars: [String: Data] = [:]
    /// Snapshot writes run one after the other, off the main actor.
    private var writeChain: Task<Void, Never> = Task {}
    private var scheduled: Task<Void, Never>?
    private var isStopped = false

    init(container: ShareContainer, serverName: String?, serverID: String?, chatList: ChatListViewModel, bots: BotsViewModel) {
        store = ShareContextStore(container: container)
        self.serverName = serverName
        self.serverID = serverID
        self.chatList = chatList
        self.bots = bots
    }

    /// Writes soon, once for any number of calls in the next two seconds.
    func schedule() {
        guard !isStopped, scheduled == nil else { return }
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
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
        let context = ShareContextBuilder.build(
            serverName: serverName, serverID: serverID, bots: bots.bots, sessions: chatList.sessions,
            avatarFile: { avatarFile(for: $0, bots: bots) }
        )
        pruneSignatures(keeping: Set(context.agents.compactMap(\.avatarFile)))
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
                AppLog.share.error("saving an avatar for the share sheet failed: \(String(describing: error), privacy: .public)")
            }
        }
        do {
            try store.write(context)
        } catch {
            AppLog.share.error("writing the share snapshot failed: \(String(describing: error), privacy: .public)")
        }
        let names = Set(context.agents.compactMap(\.avatarFile))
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
            AppLog.share.error("writing the signed-out snapshot failed: \(String(describing: error), privacy: .public)")
        }
    }
}
