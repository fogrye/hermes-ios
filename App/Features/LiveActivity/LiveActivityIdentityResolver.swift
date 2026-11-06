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
    private var avatarFiles: [String: String] = [:]

    init(chatList: ChatListViewModel, bots: BotsViewModel) {
        self.chatList = chatList
        self.bots = bots
    }

    /// `title` is the one the server announced in an event, used when the chat list does not know the chat (yet).
    func identity(storedID: String?, title: String?) -> LiveActivityCoordinator.Identity {
        let summary = storedID.flatMap { id in chatList.sessions.first { $0.id == id } }
        let profile = ProfileScope.normalized(summary?.profile)
        let bot = bots.bots.first { profile == nil ? $0.isDefault : $0.name == profile }
        let agentName = bot?.title ?? profile ?? "Hermes"
        let chatTitle = [summary?.title, title].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? "New chat"
        return LiveActivityCoordinator.Identity(
            title: chatTitle, agentName: agentName, avatarFile: avatarFile(profile: profile, bot: bot, name: agentName), profile: profile
        )
    }

    /// File name (inside `LiveActivityShared.avatarDirectory`) of the agent's round avatar, rendered on first use.
    private func avatarFile(profile: String?, bot: BotProfile?, name: String) -> String? {
        guard let directory = LiveActivityShared.avatarDirectory else { return nil }
        let image = bot.flatMap { bots.avatar(for: $0) }
        let color = bot?.meta?.color
        let scope = profile ?? "default"
        let signature = "\(scope)|\(name)|\(color ?? "")|\(image.map { "\(ObjectIdentifier($0).hashValue)" } ?? "")"
        if let cached = avatarFiles[signature] { return cached }
        let fileName = "avatar.\(scope).\(UInt(bitPattern: signature.hashValue)).png"
        let renderer = ImageRenderer(content: AvatarView(name: name, image: image, color: color.flatMap(Color.init(hex:)), size: 60))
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
            AppLog.liveActivity.error("saving the avatar failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        avatarFiles[signature] = fileName
        return fileName
    }
}
