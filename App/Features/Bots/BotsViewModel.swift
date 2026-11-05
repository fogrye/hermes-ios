import Foundation
import HermesCore
import Observation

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
    var searchText = ""

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private var coalescer: RefreshCoalescer?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    /// Profiles whose avatar was already requested, so list refreshes do not refetch images.
    @ObservationIgnored private var requestedAvatars: Set<String> = []

    init(gateway: any GatewayServicing, refreshCoalescing: Duration = .seconds(1), sleep: @escaping Sleep = Sleeper.real) {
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

    func avatar(for bot: BotProfile) -> Data? { avatars[bot.name] }

    // MARK: Loading

    func start() {
        guard eventsTask == nil else { return }
        let events = gateway.events()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if case .sessionsChanged = event.kind { coalescer?.request() }
            }
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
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

    private func reloadSilently() async {
        guard loadState == .loaded else { return }
        await fetch(showFailure: false)
    }

    private func fetch(showFailure: Bool) async {
        do {
            let profiles = try await gateway.listBots()
            bots = profiles
            loadState = .loaded
            fetchAvatars(for: profiles)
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
        Task { [weak self] in
            for bot in pending {
                guard let self else { return }
                do {
                    if let data = try await gateway.botAvatar(profile: bot.name) {
                        avatars[bot.name] = data
                    }
                } catch {
                    // Allow a retry on the next refresh; the colored initial stands in meanwhile.
                    requestedAvatars.remove(bot.name)
                }
            }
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
