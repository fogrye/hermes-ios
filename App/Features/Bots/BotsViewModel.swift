import Foundation
import HermesCore
import Observation
import UIKit

/// State of the Bots tab: profiles from the gateway, their avatars, search, ordering.
@MainActor
@Observable
final class BotsViewModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var bots: [BotProfile] = []
    private(set) var loadState: LoadState = .idle
    /// Avatar image bytes by profile name.
    private(set) var avatars: [String: Data] = [:]
    /// Decoded thumbnails of `avatars`, ready for the rows.
    private(set) var avatarImages: [String: UIImage] = [:]
    var searchText = ""
    var toast: ToastMessage?

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private var coalescer: RefreshCoalescer?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    /// Profiles whose avatar was already requested, so list refreshes do not refetch images.
    @ObservationIgnored private var requestedAvatars: Set<String> = []
    @ObservationIgnored private var avatarTask: Task<Void, Never>?
    @ObservationIgnored private var avatarQueue: [String] = []
    /// The bytes each `avatarImages` entry was decoded from.
    @ObservationIgnored private var decodedSources: [String: Data] = [:]
    /// Gateway events consumed so far; lets tests wait for "all delivered" without yielding blindly.
    @ObservationIgnored private(set) var eventsHandled = 0
    /// Ticket numbers keep an older `listBots` answer from overwriting a newer one.
    @ObservationIgnored private var fetchesStarted = 0
    @ObservationIgnored private var fetchesApplied = 0
    @ObservationIgnored private var lastLoadedAt: Date?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let staleAfter: TimeInterval

    init(
        gateway: any GatewayServicing,
        refreshCoalescing: Duration = .seconds(1),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping () -> Date = Date.init,
        staleAfter: TimeInterval = 30
    ) {
        self.now = now
        self.staleAfter = staleAfter
        self.gateway = gateway
        coalescer = RefreshCoalescer(interval: refreshCoalescing, sleep: sleep) { [weak self] in
            await self?.reloadSilently()
        }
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
            avatars[name] = nil
            avatarImages[name] = nil
            decodedSources[name] = nil
            return
        }
        avatars[name] = data
        await decodeThumbnails()
    }

    /// The agent was deleted: nothing about it stays on screen before the next fetch confirms.
    func forget(_ name: String) {
        bots.removeAll { $0.name == name }
        avatars[name] = nil
        avatarImages[name] = nil
        decodedSources[name] = nil
        requestedAvatars.remove(name)
    }

    // MARK: Loading

    func start() {
        guard eventsTask == nil else { return }
        let events = gateway.events()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if case .sessionsChanged = event.kind { coalescer?.request() }
                eventsHandled += 1
            }
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
        avatarTask?.cancel()
        avatarTask = nil
        // Names that never got an answer are asked for again after the next start.
        requestedAvatars.subtract(avatarQueue)
        avatarQueue.removeAll()
        coalescer?.cancel()
    }

    func loadIfNeeded() async {
        guard loadState == .idle else { return }
        loadState = .loading
        await fetch(showFailure: true)
    }

    func refresh() async {
        if loadState == .idle { loadState = .loading }
        await fetch(showFailure: bots.isEmpty)
    }

    /// Called whenever the Bots screen appears: what is cached stays on screen and is refreshed silently when older
    /// than `staleAfter`; a failed first load is retried.
    func revalidate() async {
        switch loadState {
        case .idle:
            await loadIfNeeded()
        case .loading:
            return
        case .failed:
            await refresh()
        case .loaded:
            guard let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) >= staleAfter else { return }
            await fetch(showFailure: false)
        }
    }

    private func reloadSilently() async {
        guard loadState == .loaded else { return }
        await fetch(showFailure: false)
    }

    private func fetch(showFailure: Bool) async {
        fetchesStarted += 1
        let ticket = fetchesStarted
        do {
            let profiles = try await gateway.listBots()
            // A newer fetch already landed: this answer is older data.
            guard ticket > fetchesApplied else { return }
            fetchesApplied = ticket
            bots = profiles
            loadState = .loaded
            lastLoadedAt = now()
            fetchAvatars(for: profiles)
            await decodeThumbnails()
        } catch {
            if (error as? AuthError) == .sessionExpired { return }
            if showFailure && bots.isEmpty {
                loadState = .failed("Could not load bots")
            } else if loadState == .loading {
                loadState = .loaded
            }
        }
    }

    /// Custom photos come from `ui_meta` immediately; profile pictures are fetched in the background.
    private func fetchAvatars(for profiles: [BotProfile]) {
        for bot in profiles {
            if let data = Self.embeddedImage(bot) { avatars[bot.name] = data }
        }
        let pending = profiles.filter { $0.hasAvatar && Self.embeddedImage($0) == nil && requestedAvatars.insert($0.name).inserted }
        guard !pending.isEmpty else { return }
        avatarQueue.append(contentsOf: pending.map(\.name))
        guard avatarTask == nil else { return }  // the running loader picks the new names up
        // One loader drains the queue in order; `stop()` cancels it.
        avatarTask = Task { [weak self] in
            while let self, !Task.isCancelled, !avatarQueue.isEmpty {
                let name = avatarQueue.removeFirst()
                do {
                    if let data = try await gateway.botAvatar(profile: name) {
                        avatars[name] = data
                        await decodeThumbnails()
                    }
                } catch {
                    // Allow a retry on the next refresh; the colored initial stands in meanwhile.
                    requestedAvatars.remove(name)
                }
            }
            if !Task.isCancelled { self?.avatarTask = nil }  // a cancelled loader was already replaced by `stop()`
        }
    }

    /// Decodes each changed avatar once, downsampled and off the main actor, so rows never decode in `body`.
    private func decodeThumbnails() async {
        for (name, data) in avatars where decodedSources[name] != data {
            decodedSources[name] = data
            avatarImages[name] = await AvatarThumbnail.make(from: data)
        }
    }

    /// Custom photos live in `ui_meta` as a data URL.
    nonisolated static func embeddedImage(_ bot: BotProfile) -> Data? {
        guard let image = bot.meta?.image, image.hasPrefix("data:"),
              let comma = image.firstIndex(of: ",")
        else { return nil }
        return Data(base64Encoded: String(image[image.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }
}
