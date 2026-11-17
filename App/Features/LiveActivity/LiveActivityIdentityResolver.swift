import HermesCore
import SwiftUI
import UIKit

/// Names and draws the chat of a running turn for its activity: the chat list knows the title and the agent, the Bots
/// list knows the agent's name, color and photo. The picture goes to the shared container as a small PNG (an activity
/// holds 4 KB, no image), named after what it shows so a changed photo is a new file.
@MainActor
final class LiveActivityIdentityResolver {
    private let chatList: ChatListViewModel
    private let bots: BotsViewModel
    private let awaitingInput: AwaitingInput
    private var avatarFiles: [String: String] = [:]

    init(chatList: ChatListViewModel, bots: BotsViewModel, awaitingInput: AwaitingInput) {
        self.chatList = chatList
        self.bots = bots
        self.awaitingInput = awaitingInput
    }

    /// What is known about a stored chat: its agent and whether it is that agent's Bot Chat.
    struct Owner: Equatable {
        /// `nil` = the default agent.
        var profile: String?
        var bot: BotProfile?
        var isBotChat: Bool
    }

    /// Who owns a stored session, from (in order) the chat list, the Bots list (a Bot Chat is hidden from the chat list,
    /// so only the bot knows it) and the profile a chat screen opened it under. `nil` = nobody knows yet.
    nonisolated static func owner(
        of storedID: String,
        rows: [SessionSummary],
        bots: [BotProfile],
        learned: String??,
        learnedBotChat: Bool = false,
        hidden: [SessionSummary] = []
    ) -> Owner? {
        let botFor = { (profile: String?) in bots.first { profile == nil ? $0.isDefault : $0.name == profile } }
        if let bot = bots.first(where: { $0.canonicalSession.map { [$0.id, $0.resolvedID].contains(storedID) } ?? false }) {
            return Owner(profile: ProfileScope.normalized(bot.name), bot: bot, isBotChat: true)
        }
        if learnedBotChat, let learned {
            return Owner(profile: learned, bot: botFor(learned), isBotChat: true)
        }
        if let row = hidden.first(where: { $0.id == storedID }) {
            let profile = ProfileScope.normalized(row.profile)
            return Owner(profile: profile, bot: botFor(profile), isBotChat: true)
        }
        if let row = rows.first(where: { $0.id == storedID }) {
            let profile = ProfileScope.normalized(row.profile)
            return Owner(profile: profile, bot: botFor(profile), isBotChat: false)
        }
        if let bot = bots.first(where: { $0.lastSession.map { [$0.id, $0.resolvedID].contains(storedID) } ?? false }) {
            return Owner(profile: ProfileScope.normalized(bot.name), bot: bot, isBotChat: false)
        }
        if let learned {
            return Owner(profile: learned, bot: botFor(learned), isBotChat: false)
        }
        return nil
    }

    /// Loads what an owner lookup needs when it found nobody (a cold start before the lists arrived).
    func prepare(storedID: String) async {
        if owner(of: storedID) != nil { return }
        async let list: Void = chatList.refresh()
        async let botList: Void = bots.refresh()
        _ = await (list, botList)
    }

    private func owner(of storedID: String) -> Owner? {
        Self.owner(
            of: storedID, rows: chatList.sessions, bots: bots.bots, learned: awaitingInput.knownProfile(forStored: storedID),
            learnedBotChat: awaitingInput.isKnownBotChat(storedID), hidden: chatList.hiddenRows
        )
    }

    /// `title` is the one the server announced in an event (the newest word on the chat's title), used before the chat
    /// list knows the chat. A Bot Chat shows its agent's name.
    func identity(storedID: String?, title: String?) -> LiveActivityCoordinator.Identity {
        let owner = storedID.flatMap { owner(of: $0) }
        let summary = storedID.flatMap { id in chatList.sessions.first { $0.id == id } }
        let profile = owner?.profile
        let bot = owner?.bot ?? bots.bots.first { profile == nil ? $0.isDefault : $0.name == profile }
        // A cold start draws the agent from what the last launch saw until the Bots list has loaded, so the card never
        // shows an initial in a generic circle that later turns into the agent's real avatar.
        let look = bot.map(AgentLookSnapshot.init) ?? bots.lookSnapshot(forProfile: ProfileScope.normalized(profile))
        let agentName = look?.title ?? profile ?? "Hermes"
        let chatTitle = Self.chatTitle(isBotChat: owner?.isBotChat ?? false, agentName: agentName, announced: title, listed: summary?.title)
        return LiveActivityCoordinator.Identity(
            title: chatTitle, agentName: agentName, avatarFile: avatarFile(profile: profile, snapshot: look, name: agentName),
            profile: profile
        )
    }

    nonisolated static func chatTitle(isBotChat: Bool, agentName: String, announced: String?, listed: String?) -> String {
        if isBotChat { return agentName }
        return [announced, listed].lazy.compactMap { $0 }.map(ChatPreview.friendly).first { !$0.isEmpty } ?? "New chat"
    }

    /// File name (inside `LiveActivityShared.avatarDirectory`) of the agent's round avatar, rendered on first use.
    private func avatarFile(profile: String?, snapshot: AgentLookSnapshot?, name: String) -> String? {
        guard let directory = LiveActivityShared.avatarDirectory else { return nil }
        let image = snapshot.flatMap { bots.avatarImage(named: $0.name) }
        let look = snapshot.map { AvatarLook($0) }
        // The picture is still on its way: the card shows the initial until a later identity() finds it.
        if look?.hasPhoto == true, image == nil { return nil }
        let scope = profile ?? "default"
        let signature = [
            scope, name, snapshot?.color ?? "", snapshot?.shape ?? "", snapshot?.emoji ?? "", snapshot?.custom == true ? "custom" : "",
            look?.hasPhoto == true ? "photo" : "", look?.isHermes == true ? "mark" : "", image.map { "\(ObjectIdentifier($0).hashValue)" } ?? "",
        ].joined(separator: "|")
        if let cached = avatarFiles[signature] { return cached }
        let fileName = "avatar.\(scope).\(UInt(bitPattern: signature.hashValue)).png"
        let content = look.map { AvatarView(name: name, image: image, look: $0, size: 60) }
            ?? AvatarView(name: name, image: image, color: nil, size: 60)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        guard let png = renderer.uiImage?.pngData() else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Older renderings of the same agent go.
            let old = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for stale in old where stale.hasPrefix("avatar.\(scope).") && stale != fileName {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(stale))
            }
            try png.write(to: directory.appendingPathComponent(fileName), options: .atomic)
        } catch {
            AppLog.liveActivity.error("saving the avatar failed: \(String(describing: error), privacy: .private)")
            return nil
        }
        avatarFiles[signature] = fileName
        return fileName
    }
}
