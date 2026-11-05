import Foundation
import HermesCore
import Observation

/// Everything that exists while one account is signed in: services, the long-lived tab view models and the
/// gateway lifecycle. Created by `AppModel` on sign-in, torn down on sign-out.
/// (`makeChatViewModel(for:)` lives in `AppSession+Chat.swift`.)
@MainActor
@Observable
final class AppSession {
    let account: Account
    let dashboard: any DashboardServicing
    let gateway: any GatewayServicing
    let preferences: Preferences
    let media: MediaFactory
    /// Half-typed messages of this account's chats, kept while the app runs.
    let drafts = ChatDraftStore()
    let chatList: ChatListViewModel
    /// Chats that wait for the user's answer to an approval or clarify request (row marker and Chats tab badge).
    let awaitingInput: AwaitingInput
    let bots: BotsViewModel
    /// The scheduled jobs (Scheduled tab).
    let cron: CronViewModel
    let settings: SettingsViewModel
    /// The host's model catalog, shared by every chat and Settings.
    let models: ModelCatalog
    /// Which models the pickers list, which are starred: kept on this device, per gateway.
    let modelFilter: ModelFilterStore
    /// What each chat last showed as model and reasoning level (its next opening starts from it).
    let modelSnapshots: ModelSnapshotStore
    /// Stored transcripts of recently seen chats (instant re-open) and the background fill of it.
    let transcripts: TranscriptCache
    let prefetcher: HistoryPrefetcher

    /// Latest gateway socket state (drives the "Reconnecting to Hermes…" banner).
    private(set) var connectionState: GatewayConnectionState = .disconnected

    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    /// Agent pages by profile name, kept for the session so reopening one shows what it last knew at once.
    @ObservationIgnored private var agentPages: [String: AgentPageViewModel] = [:]
    @ObservationIgnored private var warmUpTask: Task<Void, Never>?
    /// The gateway start; exposed so callers (and tests) can wait for it.
    @ObservationIgnored private(set) var startTask: Task<Void, Never>?

    init(
        account: Account,
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        cron: any CronServicing,
        preferences: Preferences,
        media: MediaFactory,
        sleep: @escaping Sleep = Sleeper.real,
        signOut: @escaping () async -> Void
    ) {
        self.account = account
        self.dashboard = dashboard
        self.gateway = gateway
        self.preferences = preferences
        self.media = media
        chatList = ChatListViewModel(
            dashboard: dashboard, gateway: gateway, sleep: sleep, pins: LocalPinStore(server: account.server.description)
        )
        // Its poll interval is real time: the injected `sleep` of the other timers may return at once (tests), which
        // would turn the poll into a busy loop.
        awaitingInput = AwaitingInput(gateway: gateway)
        let bots = BotsViewModel(gateway: gateway, sleep: sleep)
        self.cron = CronViewModel(cron: cron, gateway: gateway, sleep: sleep)
        self.bots = bots
        let models = ModelCatalog(dashboard: dashboard)
        self.models = models
        let modelFilter = ModelFilterStore(server: account.server.description)
        self.modelFilter = modelFilter
        modelSnapshots = ModelSnapshotStore(server: account.server.description)
        settings = SettingsViewModel(
            account: account, dashboard: dashboard, preferences: preferences, catalog: models, filter: modelFilter,
            signOut: signOut
        )
        let transcripts = TranscriptCache()
        self.transcripts = transcripts
        prefetcher = HistoryPrefetcher(dashboard: dashboard, cache: transcripts)
    }

    /// The connection as the navigation bars show it (after a short grace delay).
    let status = ConnectionStatus()

    /// True while the socket is down and retrying.
    var isReconnecting: Bool {
        if case .reconnecting = connectionState { return true }
        return false
    }

    /// Opens the gateway and starts the long-lived subscriptions, then warms everything the tabs show (chat list,
    /// bots with avatars, settings facts, the newest transcripts) so no tab starts empty. Idempotent.
    func begin() {
        guard startTask == nil else { return }
        let states = gateway.connectionStates()
        connectionTask = Task { [weak self] in
            for await state in states {
                guard let self else { return }
                connectionState = state
                status.update(state)
            }
        }
        chatList.agentProfiles = { [bots] in bots.bots.filter { !$0.isDefault }.map(\.name) }
        chatList.start()
        awaitingInput.start()
        bots.start()
        self.cron.start()
        let gateway = gateway
        let start = Task { await gateway.start() }
        startTask = start
        let chatList = chatList
        let bots = bots
        let settings = settings
        let models = models
        let cron = cron
        chatList.onSessionsLoaded = { [weak self] sessions in
            self?.prefetcher.prefetch(HistoryPrefetcher.candidates(in: sessions))
        }
        warmUpTask = Task {
            await start.value  // gateway requests (bots) need the socket to have been started
            async let list: Void = chatList.loadIfNeeded()
            async let botList: Void = bots.loadIfNeeded()
            async let facts: Void = settings.load()
            async let modelOptions: Void = models.load(profile: nil)
            async let jobs: Void = cron.loadIfNeeded()
            _ = await (list, botList, facts, modelOptions, jobs)
        }
    }

    /// Stops the gateway and every subscription.
    func end() async {
        connectionTask?.cancel()
        connectionTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil
        prefetcher.cancelAll()
        chatList.onSessionsLoaded = nil
        transcripts.removeAll()
        chatList.stop()
        awaitingInput.stop()
        bots.stop()
        cron.stop()
        await startTask?.value
        startTask = nil
        await gateway.stop()
    }

    /// The New Agent sheet's model; `cloneFrom` starts it as a copy of that agent ("Duplicate").
    func makeNewAgentModel(cloneFrom: String?) -> NewAgentViewModel {
        NewAgentViewModel(gateway: gateway, bots: bots, catalog: models, filter: modelFilter, cloneFrom: cloneFrom)
    }

    /// The job editor sheet's model (a new job, or an existing one).
    func makeCronEditor(_ mode: CronEditorModel.Mode) -> CronEditorModel {
        CronEditorModel(mode: mode, cron: cron, agents: bots.bots, catalog: models, filter: modelFilter)
    }

    /// The page of agent `name` (created on first use).
    func agentPage(named name: String) -> AgentPageViewModel {
        if let page = agentPages[name] { return page }
        let page = AgentPageViewModel(
            name: name, gateway: gateway, dashboard: dashboard, bots: bots, catalog: models, filter: modelFilter
        )
        page.onModelChanged = { [weak self] in
            guard let self, name == "default" else { return }
            Task { await self.settings.load() }
        }
        page.onDeleted = { [weak self] name in self?.agentWasDeleted(name) }
        agentPages[name] = page
        return page
    }

    private func agentWasDeleted(_ name: String) {
        agentPages[name] = nil
        bots.forget(name)
        Task {
            await bots.refresh()
            chatList.requestRefresh()
        }
    }
}
