import Foundation
import HermesCore
import Observation
import UIKit

/// State of the Bots tab: profiles from the gateway, their avatars, search, ordering.
@MainActor
@Observable
final class BotsViewModel {
    private(set) var bots: [BotProfile] = []
    var loadState: LoadState { live.state }
    /// Decoded, downsampled avatar thumbnails by profile name, ready for the rows.
    private(set) var avatarImages: [String: UIImage] = [:]
    var searchText = ""
    var toast: ToastMessage?

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let live: LiveRefresh
    /// Profiles whose avatar was already requested, so list refreshes do not refetch images.
    @ObservationIgnored private var requestedAvatars: Set<String> = []
    @ObservationIgnored private var avatarTask: Task<Void, Never>?
    @ObservationIgnored private var avatarQueue: [String] = []
    /// The bytes each `avatarImages` entry was (or is being) decoded from.
    @ObservationIgnored private var decodedSources: [String: Data] = [:]

    init(
        gateway: any GatewayServicing,
        refreshCoalescing: Duration = .seconds(1),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping () -> Date = Date.init,
        staleAfter: TimeInterval = 30
    ) {
        self.gateway = gateway
        live = LiveRefresh(
            gateway: gateway, configuration: .init(coalescing: refreshCoalescing, staleAfter: staleAfter),
            sleep: sleep, now: now,
            isTrigger: { if case .sessionsChanged = $0 { true } else { false } }
        )
        live.fetch = { [weak self] _ in await self?.fetch() }
    }

    // MARK: Derived

    /// Visible bots in display order: pinned first, then most recent activity, then name.
    var visibleBots: [BotProfile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.sorted(bots.filter { bot in
            guard !(bot.meta?.hidden ?? false) else { return false }
            return query.isEmpty || Self.matches(bot, query: query)
        })
    }

    nonisolated static func sorted(_ bots: [BotProfile]) -> [BotProfile] {
        bots.sorted { lhs, rhs in
            let lp = lhs.meta?.pinned ?? false, rp = rhs.meta?.pinned ?? false
            if lp != rp { return lp }
            let ld = lhs.lastActive, rd = rhs.lastActive
            if ld != rd {
                guard let ld else { return false }
                guard let rd else { return true }
                return ld > rd
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    nonisolated static func matches(_ bot: BotProfile, query: String) -> Bool {
        [bot.title, bot.name, bot.description, bot.model]
            .compactMap { $0 }
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }

    func avatar(for bot: BotProfile) -> UIImage? { avatarImages[bot.name] }
    func avatarImage(named name: String) -> UIImage? { avatarImages[name] }

    func bot(named name: String) -> BotProfile? { bots.first { $0.name == name } }

    /// Shows an edit at once on every screen; the next fetch replaces it with what the server holds.
    func applyLocally(_ name: String, _ edit: (inout BotProfile) -> Void) {
        guard let index = bots.firstIndex(where: { $0.name == name }) else { return }
        edit(&bots[index])
    }

    /// A new photo (or `nil`: the photo was removed) for `name`, shown at once.
    func setAvatar(_ data: Data?, for name: String) async {
        requestedAvatars.insert(name)
        guard let data else {
            avatarImages[name] = nil
            decodedSources[name] = nil
            return
        }
        await decode(data, for: name)
    }

    /// The agent was deleted: nothing about it stays on screen before the next fetch confirms.
    func forget(_ name: String) {
        bots.removeAll { $0.name == name }
        avatarImages[name] = nil
        decodedSources[name] = nil
        requestedAvatars.remove(name)
    }

    // MARK: Loading

    func start() { live.start() }

    func stop() {
        live.stop()
        avatarTask?.cancel()
        avatarTask = nil
        // Names that never got an answer are asked for again after the next start.
        requestedAvatars.subtract(avatarQueue)
        avatarQueue.removeAll()
    }

    func loadIfNeeded() async { await live.loadIfNeeded() }

    func refresh() async { await live.refresh() }

    /// Called whenever the Bots screen appears: what is cached stays on screen and is refreshed silently when older
    /// than `staleAfter`; a failed first load is retried.
    func revalidate() async { await live.revalidate() }

    /// Resolves once the background avatar loader has drained its queue.
    func avatarLoadsFinished() async {
        await avatarTask?.value
    }

    private func fetch() async {
        let ticket = live.beginFetch()
        do {
            let profiles = try await gateway.listBots()
            // A newer fetch already landed: this answer is older data.
            guard live.accept(ticket) else { return }
            bots = profiles
            fetchAvatars(for: profiles)
            for bot in profiles {
                if let data = Self.embeddedImage(bot) { await decode(data, for: bot.name) }
            }
        } catch {
            live.fail(error, message: "Couldn't load bots", hasData: !bots.isEmpty)
        }
    }

    /// Profile pictures are fetched in the background, one at a time (custom photos come from `ui_meta` at once).
    private func fetchAvatars(for profiles: [BotProfile]) {
        let pending = profiles.filter { $0.hasAvatar && Self.embeddedImage($0) == nil && requestedAvatars.insert($0.name).inserted }
        guard !pending.isEmpty else { return }
        avatarQueue.append(contentsOf: pending.map(\.name))
        guard avatarTask == nil else { return }  // the running loader picks the new names up
        // One loader drains the queue in order; `stop()` cancels it.
        avatarTask = Task { [weak self] in
            while let self, !Task.isCancelled, !avatarQueue.isEmpty {
                let name = avatarQueue.removeFirst()
                do {
                    if let data = try await gateway.botAvatar(profile: name) { await decode(data, for: name) }
                } catch {
                    // Allow a retry on the next refresh; the colored initial stands in meanwhile.
                    requestedAvatars.remove(name)
                }
            }
            if !Task.isCancelled { self?.avatarTask = nil }  // a cancelled loader was already replaced by `stop()`
        }
    }

    /// Decodes an avatar once, downsampled and off the main actor, so rows never decode in `body`. An answer for bytes
    /// that a newer photo has replaced meanwhile is dropped.
    private func decode(_ data: Data, for name: String) async {
        guard decodedSources[name] != data else { return }
        decodedSources[name] = data
        let image = await AvatarThumbnail.make(from: data)
        guard decodedSources[name] == data else { return }
        avatarImages[name] = image
    }

    /// Custom photos live in `ui_meta` as a data URL.
    nonisolated static func embeddedImage(_ bot: BotProfile) -> Data? {
        guard let image = bot.meta?.image, image.hasPrefix("data:"),
              let comma = image.firstIndex(of: ",")
        else { return nil }
        return Data(base64Encoded: String(image[image.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }
}
