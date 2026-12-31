import Foundation
import HermesCore
import HermesShare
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
    /// Shows running turns as Live Activities and answers approvals tapped on the Lock Screen.
    let liveActivity: LiveActivityCoordinator
    /// Names and attributes chats for activities and links (which agent owns a stored session).
    let identities: LiveActivityIdentityResolver
    /// Voice conversations (one at a time), their Live Activity and Read aloud.
    let voice: VoiceSessionCoordinator
    /// What names this server in a notification (`ServerCache.digest`): a tap on another server's notification is not opened here.
    let serverID: String
    /// Which chats and group chats are in front of the user (no notification is wanted for them).
    let openChats = OpenChatTracker()
    /// This device's notifications with the server's plugin: token, switches, permission, the foreground lease.
    let notifications: NotificationRegistry
    /// The chats this phone started or wrote into, told to the server's plugin (notices are for these chats only).
    let ownSessions: OwnSessionReporter
    /// Answers an approval or a question given from a notification's button.
    let notificationAnswers: NotificationAnswerer
    let bots: BotsViewModel
    /// Group chats (rooms) of the gateway, when it can host them; `nil` for a gateway that is not a `RoomServicing`.
    let roomsEnvironment: RoomsEnvironment?
    let rooms: RoomsViewModel?
    /// The scheduled jobs (Scheduled tab).
    let cron: CronViewModel
    /// The project tree behind the grouped Chats list, each agent's active project (where its new chats start) and moving chats.
    let projects: ProjectsModel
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
    /// Where the reader left each chat and group chat in the middle: they open there (kept on disk with the transcripts).
    let positions: TranscriptPositionStore
    /// What the running turns this socket sees are doing (the live line of a chat row).
    let runningTools: RunningTools
    /// The connection as the navigation bars show it (after a short grace delay) and as Settings states it.
    let status = ConnectionStatus()
    /// Takes over what the Share extension handed over; its chat's composer starts with it.
    let shareInbox: ShareInbox
    /// Keeps the snapshot of agents and recent chats the share sheet reads (`nil` where the App Group is not available).
    @ObservationIgnored let sharePublisher: ShareContextPublisher?
    /// The file browser's state (listings, downloads, uploads); `nil` for a dashboard that is not a `FilesServicing`.
    let files: FilesStore?
    /// The sign-in proxy in front of the gateway stopped accepting this account's cookies. The account is kept; requests
    /// fail until the user signs in to the proxy again (`signInToProxy`).
    private(set) var proxyLapsed = false
    /// The re-sign-in prompt is up (shown once per lapse; Settings offers the same action afterwards).
    var showsProxyPrompt = false
    /// A proxy sign-in sheet is open.
    private(set) var isSigningInToProxy = false
    /// Runs the proxy sign-in and hands the cookies to the dashboard client; installed by `AppModel`.
    @ObservationIgnored var proxySignIn: (@MainActor () async -> Void)?
    /// A reconnect that `reconnect()` started is diagnosing the account (Settings disables its action meanwhile).
    private(set) var isReconnecting = false

    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private let memory: any MemoryServicing
    /// The server's cached lists on disk (`nil` in tests); wiped when the session ends.
    @ObservationIgnored private let cache: ServerCache?
    /// Everything that is stopped when the session ends.
    @ObservationIgnored private let scoped: [any SessionScoped]
    @ObservationIgnored private let sessionTasks = SessionTasks()
    @ObservationIgnored private let agentScreens = AgentScreens()
    @ObservationIgnored private var warmUpTask: Task<Void, Never>?
    /// Pauses the automatic restarts of a refused gateway.
    @ObservationIgnored private let sleep: Sleep
    /// Sockets refused in a row since the gateway last connected (the exponent of the next restart's delay).
    @ObservationIgnored private var refusals = 0
    /// Bumped whenever a restart is scheduled, made or no longer wanted; a waiting restart that finds it changed gives up.
    @ObservationIgnored private var recoveryGeneration = 0
    /// `end()` began: no gateway restart may start from here on.
    @ObservationIgnored private var isEnding = false
    /// The gateway start; exposed so callers (and tests) can wait for it.
    @ObservationIgnored private(set) var startTask: Task<Void, Never>?

    /// `defaults` holds this device's per-server state (pins, model choices and list preferences).
    init( // swiftlint:disable:this function_body_length - the composition root builds every object the session owns
        account: Account,
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        cron: any CronServicing,
        memory: any MemoryServicing,
        projects: any ProjectsServicing,
        preferences: Preferences,
        media: MediaFactory,
        defaults: UserDefaults,
        cache: ServerCache? = nil,
        shareContainer: ShareContainer? = nil,
        roomService: (any RoomServicing)? = nil,
        sleep: @escaping Sleep = Sleeper.real,
        signOut: @escaping () async -> Void
    ) {
        self.account = account
        self.sleep = sleep
        self.cache = cache
        self.dashboard = dashboard
        self.gateway = gateway
        self.preferences = preferences
        self.media = media
        self.memory = memory
        let server = account.server.description
        files = (dashboard as? any FilesServicing).map { service in
            FilesStore(service: service, server: server, defaults: defaults) { [dashboard] path in try await dashboard.media(path: path) }
        }
        chatList = ChatListViewModel(
            dashboard: dashboard, gateway: gateway, pins: LocalPinStore(server: server, defaults: defaults), sleep: sleep,
            snapshot: cache.map { ListSnapshotPersistence(name: "Chats", cache: $0) }
        )
        awaitingInput = AwaitingInput(gateway: gateway)
        chatList.isTurnRunning = { [weak awaitingInput] session in
            awaitingInput?.isWorking(session.id, serverActive: session.isActive) ?? session.isActive
        }
        bots = BotsViewModel(
            gateway: gateway, sections: BotSectionStore(server: server, defaults: defaults),
            looks: cache.map(AgentLookPersistence.init(cache:)), sleep: sleep
        )
        self.cron = CronViewModel(
            cron: cron, gateway: gateway, sleep: sleep, snapshot: cache.map { ListSnapshotPersistence(name: "Schedules", cache: $0) }
        )
        self.projects = ProjectsModel(
            service: projects, gateway: gateway, server: server, defaults: defaults,
            persistence: cache.map { ListSnapshotPersistence(name: "Projects", cache: $0) }, sleep: sleep
        )
        let models = ModelCatalog(dashboard: dashboard)
        self.models = models
        let modelFilter = ModelFilterStore(server: server, defaults: defaults)
        self.modelFilter = modelFilter
        modelSnapshots = ModelSnapshotStore(server: server, defaults: defaults)
        let transcripts = TranscriptCache(
            persistence: cache.map { ListSnapshotPersistence(name: "Previews", cache: $0) }, disk: cache.map(TranscriptDisk.init(cache:))
        )
        self.transcripts = transcripts
        let positions = TranscriptPositionStore(persistence: cache.map { ListSnapshotPersistence(name: "Positions", cache: $0) })
        self.positions = positions
        settings = SettingsViewModel(
            account: account, dashboard: dashboard, preferences: preferences, catalog: models, filter: modelFilter,
            storage: CacheStorage(
                size: { await transcripts.storedBytes() },
                clear: {
                    positions.removeAll()
                    await transcripts.clear()
                }
            ),
            diagnostics: .standard,
            signOut: signOut
        )
        prefetcher = HistoryPrefetcher(dashboard: dashboard, cache: transcripts)
        let toolsAwaitingInput = awaitingInput
        let shown: () -> Bool = { [preferences] in preferences.showToolActivity }
        runningTools = RunningTools(gateway: gateway, storedID: { toolsAwaitingInput.storedID(forRuntime: $0) }, showsToolActivity: shown)
        let identities = LiveActivityIdentityResolver(chatList: chatList, bots: bots, awaitingInput: awaitingInput)
        self.identities = identities
        let awaitingInput = awaitingInput
        // The server's Live Activity plugin (when it has one) sends the activity's updates through APNs while the app is suspended.
        let pushCache = PerServerDefaults<String>(prefix: "liveActivity.push.", server: server, defaults: defaults)
        let serverPush = LiveActivityPushRegistry(
            service: dashboard as? any LiveActivityPushServicing, deviceID: LiveActivityPushEnvironment.deviceID(defaults: defaults),
            environment: LiveActivityPushEnvironment.current, bundleID: Bundle.main.bundleIdentifier ?? "xyz.kuvshynov.hermes",
            cached: LiveActivityPushAvailability(cacheValue: pushCache.load()), remember: { pushCache.save($0.cacheValue) }
        )
        liveActivity = LiveActivityCoordinator(
            gateway: gateway, host: ActivityKitHost(), preferences: preferences, serverPush: serverPush,
            storedIDLookup: { awaitingInput.storedID(forRuntime: $0) },
            identity: { identities.identity(storedID: $0, title: $1) }
        )
        liveActivity.prepareIdentity = { await identities.prepare(storedID: $0) }
        liveActivity.chatsInFront = { [openChats] in openChats.openIDs }
        openChats.onLooked = { [weak liveActivity] in liveActivity?.chatOpened($0) }
        let voice = VoiceSessionCoordinator(
            dashboard: dashboard, preferences: preferences, identity: { identities.identity(storedID: $0, title: $1) }
        )
        self.voice = voice
        // The voice session speaks for its chat: that chat's turns get no activity of their own meanwhile.
        liveActivity.suppresses = { [weak voice] runtimeID in voice?.active?.runtimeID == runtimeID }
        // Regular notifications (the server's plugin sends them): this device's token and switches, and who answers a button.
        let serverDigest = ServerCache.digest(server: server)
        serverID = serverDigest
        let notificationCache = PerServerDefaults<String>(prefix: "notifications.state.", server: server, defaults: defaults)
        let cachedNotifications = (notificationCache.load() ?? "").split(separator: "|").map(String.init)
        let notifications = NotificationRegistry(
            service: dashboard as? any NotificationPushServicing, center: SystemNotificationCenter.shared, tracker: openChats,
            deviceID: LiveActivityPushEnvironment.deviceID(defaults: defaults), environment: LiveActivityPushEnvironment.current,
            bundleID: Bundle.main.bundleIdentifier ?? "xyz.kuvshynov.hermes", serverID: serverDigest,
            preferences: { [preferences] in preferences.notificationEvents },
            cachedAvailability: NotificationAvailability(cacheValue: cachedNotifications.first),
            cachedPermission: cachedNotifications.last.flatMap(NotificationPermission.init(rawValue:)) ?? .notDetermined,
            hasAsked: defaults.bool(forKey: "notifications.asked"), markAsked: { defaults.set(true, forKey: "notifications.asked") },
            sleep: sleep, remember: { notificationCache.save("\($0.cacheValue)|\($1.rawValue)") }
        )
        self.notifications = notifications
        liveActivity.serverAlerts = { [weak notifications] in notifications?.serverAlerts ?? false }
        let ownSessions = OwnSessionReporter(
            service: dashboard as? any NotificationPushServicing, deviceID: LiveActivityPushEnvironment.deviceID(defaults: defaults),
            store: PerServerDefaults(prefix: "notifications.ownSessions.", server: server, defaults: defaults), sleep: sleep
        )
        self.ownSessions = ownSessions
        notifications.onRegistered = { [weak ownSessions] in ownSessions?.resendKnown() }
        let answers = NotificationAnswerer(gateway: gateway, sleep: sleep)
        answers.profileOf = { stored in
            await identities.prepare(storedID: stored)
            return identities.identity(storedID: stored, title: nil).profile
        }
        notificationAnswers = answers
        let botsModel = bots
        let roomGateway = roomService ?? (gateway as? any RoomServicing)
        let environment = roomGateway.map { RoomsEnvironment(service: $0, bots: botsModel, sleep: sleep, positions: positions) }
        roomsEnvironment = environment
        let roomsModel = environment?.makeRoomsViewModel()
        rooms = roomsModel
        (shareInbox, sharePublisher) = Self.makeShare(
            container: shareContainer, account: account, chatList: chatList, bots: botsModel, rooms: roomsModel
        )
        // Stopped in this order when the session ends: the models that call into the Live Activity before it, which
        // goes last because its stop waits for the activities to end.
        var scoped: [any SessionScoped] = []
        if let sharePublisher { scoped.append(sharePublisher) }
        scoped += [prefetcher, chatList, self.projects, awaitingInput, runningTools, bots, self.cron]
        if let rooms { scoped.append(rooms) }
        if let files { scoped.append(files) }
        scoped += [agentScreens, sessionTasks, ownSessions, notifications, liveActivity]
        self.scoped = scoped
    }

    /// The share sheet's two halves: the inbox that takes over what the extension handed over and the publisher of the
    /// snapshot it reads (`nil` where the App Group is not available).
    private static func makeShare(
        container: ShareContainer?, account: Account, chatList: ChatListViewModel, bots: BotsViewModel, rooms: RoomsViewModel?
    ) -> (ShareInbox, ShareContextPublisher?) {
        let serverDigest = ServerCache.digest(server: account.server.description)
        let inbox = ShareInbox(store: container.map(ShareImportStore.init(container:)), serverID: serverDigest)
        let publisher = container.map {
            ShareContextPublisher(
                container: $0, serverName: account.server.baseURL.host(percentEncoded: false), serverID: serverDigest,
                chatList: chatList, bots: bots, rooms: rooms
            )
        }
        return (inbox, publisher)
    }

    /// What the Chats search reads besides a chat's title and preview: whose chat it is, which project it runs in, and the last
    /// message of its cached transcript (what its row says under the title).
    private static func searchFields(
        bots: BotsViewModel, projects: ProjectsModel, previews: ChatPreviewStore
    ) -> (SessionSummary) -> [String] {
        { session in
            var fields = [bots.agentName(forProfile: session.profile)]
            if let handle = ProfileScope.normalized(session.profile) { fields.append(handle) }
            if let workspace = projects.workspaceInfo(for: session) { fields.append(workspace.name) }
            if let last = previews.preview(for: session.key) { fields.append(last.text) }
            return fields
        }
    }

    /// Opens the gateway and starts the long-lived subscriptions, then warms everything the tabs show (chat list,
    /// bots with avatars, settings facts, the newest transcripts) so no tab starts empty. Idempotent.
    func begin() {
        guard startTask == nil else { return }
        sharePublisher?.publishNow()
        shareInbox.purgeStale()
        transcripts.preload()
        let states = gateway.connectionStates()
        connectionTask = Task { [weak self] in
            for await state in states {
                guard let self else { return }
                status.update(state)
                switch state {
                case .connected: gatewayConnected()
                case .failed: gatewayRefused()
                default: break
                }
            }
        }
        chatList.agentProfiles = { [bots] in bots.bots.filter { !$0.isDefault }.map(\.name) }
        chatList.searchFields = Self.searchFields(bots: bots, projects: projects, previews: transcripts.previews)
        chatList.onSessionsLoaded = { [weak self] sessions in
            guard let self else { return }
            let changed = transcripts.sessionsListed(sessions)
            sharePublisher?.schedule()
            let candidates = HistoryPrefetcher.candidates(in: sessions)
            // A changed chat that is refetched keeps its old preview until the new one lands; any other drops it.
            transcripts.previews.reconcile(listed: sessions, dropping: changed.subtracting(candidates.map(\.key)))
            prefetcher.prefetch(candidates)
        }
        wireBotChatCache()
        chatList.start()
        projects.onSessionMoved = { [weak chatList] session, move in chatList?.applyWorkspace(move, to: session) }
        projects.start()
        awaitingInput.onRequestResolved = { [weak self] in self?.liveActivity.requestResolved(id: $0) }
        awaitingInput.onRequestsReplaced = { [weak self] runtime, stored, open, turnStartedAt in
            self?.liveActivity.requestsReplaced(runtimeID: runtime, storedID: stored, with: open, turnStartedAt: turnStartedAt)
        }
        liveActivity.onAnswered = { [weak self] requestID, storedID in
            self?.awaitingInput.answered(requestID: requestID, storedID: storedID)
        }
        liveActivity.start()
        notificationAnswers.onAnswered = { [weak self] requestID, storedID in
            self?.awaitingInput.answered(requestID: requestID, storedID: storedID)
        }
        notifications.start(token: NotificationTokenHub.shared.token, turns: gateway.events())
        NotificationTokenHub.shared.onToken = { [weak self] in self?.notifications.tokenReceived($0) }
        awaitingInput.start()
        runningTools.start()
        bots.start()
        cron.start()
        let gateway = gateway
        let start = Task { await gateway.start() }
        startTask = start
        let chatList = chatList
        let bots = bots
        let settings = settings
        let models = models
        let cron = cron
        let rooms = rooms
        let projects = projects
        warmUpTask = Task {
            await start.value  // gateway requests (bots) need the socket to have been started
            async let list: Void = chatList.loadIfNeeded()
            async let botList: Void = bots.loadIfNeeded()
            async let facts: Void = settings.load()
            async let modelOptions: Void = models.load(profile: nil)
            async let jobs: Void = cron.loadIfNeeded()
            async let projectTree: Void = projects.loadIfNeeded()
            _ = await (list, botList, facts, modelOptions, jobs, projectTree)
            await rooms?.loadIfNeeded()
        }
    }

    /// A Bot Chat is a hidden session: the chat list never reports it, so the roster says when its saved copy is out of date
    /// and which ones to keep warm (the pinned agents' and the most recently active).
    private func wireBotChatCache() {
        bots.onRosterLoaded = { [weak self] roster in
            guard let self else { return }
            transcripts.botChatsListed(roster)
            prefetcher.prefetch(keys: HistoryPrefetcher.botChatCandidates(in: roster))
        }
    }

    /// The app became active or went to the background. Coming back checks the socket at once (a connection that died
    /// while suspended is replaced without waiting for the heartbeat) and refreshes what may have changed meanwhile;
    /// the slow poll for chats that wait for an answer runs only while the app is active. Leaving writes what the
    /// transcript cache still holds for the disk (its own timer waits two seconds, and a phone put away, or an app swiped
    /// off the switcher, right after a chat was opened lost that chat's offline copy).
    func scenePhaseChanged(isActive: Bool) {
        if !isActive {
            sharePublisher?.publishNow()
            transcripts.flushDisk()
        }
        awaitingInput.setForeground(isActive)
        liveActivity.scenePhaseChanged(isActive: isActive)
        notifications.setForeground(isActive)
        notifications.setBadge(awaitingInput.count)
        if isActive { Task { await notifications.refresh() } }
        guard isActive, startTask != nil else { return }
        reconnectAndRefresh()
    }

    /// The app is in the background (not only inactive: a banner is shown to an inactive app's chat as if it were open).
    func sceneEnteredBackground() {
        notifications.repostWaiting(NotificationRouter.shared.takeHeld(), isWaiting: { [awaitingInput] in awaitingInput.isAwaiting($0) })
    }

    /// The socket is checked at once and every live list revalidates.
    private func reconnectAndRefresh() {
        // A refused socket does not retry by itself (`reconnectNow` ignores it): it is opened again, with the backoff reset.
        let isRefused = if case .failed = status.state { true } else { false }
        if isRefused {
            recoveryGeneration += 1
            refusals = 0
        }
        sessionTasks.run { [weak self, gateway, awaitingInput] in
            if isRefused {
                await self?.restartGateway()
            } else {
                await gateway.reconnectNow()
            }
            // The socket died while suspended: ask which chats still wait once it is back.
            await awaitingInput.refresh()
        }
        chatList.requestRefresh()
        sessionTasks.run { [bots, cron, projects] in
            await bots.revalidate()
            await cron.revalidate()
            await projects.revalidate()
        }
    }

    // MARK: Refused socket

    /// The gateway connected: the next refusal starts its backoff over, and a restart still waiting is not needed.
    private func gatewayConnected() {
        refusals = 0
        recoveryGeneration += 1
    }

    /// The gateway refused authentication and stopped for good. The account is asked whether it is still good: expired
    /// (`AppModel` moves to Login) or lapsed at the proxy (the prompt and Settings take over) end it here; anything else
    /// (the server answers, or cannot be reached) opens the socket again after a delay that doubles with every refusal
    /// in a row, so a server that keeps refusing the socket while REST works is not hammered.
    private func gatewayRefused() {
        recoveryGeneration += 1
        let generation = recoveryGeneration
        let delay = Duration.seconds(min(60, 1 << min(refusals, 6)))
        refusals += 1
        sessionTasks.run { [weak self] in
            guard let self, await accountIsAccepted() else { return }
            try? await sleep(delay)
            guard generation == recoveryGeneration else { return }
            await restartGateway()
        }
    }

    /// The user asked to reconnect (Settings): the account is checked, and unless it is expired or lapsed at the proxy the
    /// socket opens at once.
    func reconnect() async {
        guard startTask != nil, !isEnding, !isReconnecting else { return }
        isReconnecting = true
        defer { isReconnecting = false }
        recoveryGeneration += 1
        refusals = 0
        guard await accountIsAccepted() else { return }
        await restartGateway()
    }

    /// `false` when the server or the sign-in proxy turned the account down; every other outcome (an answer, offline,
    /// a server error) says nothing against it.
    private func accountIsAccepted() async -> Bool {
        do {
            _ = try await dashboard.me()
            return true
        } catch AuthError.sessionExpired {
            return false
        } catch AuthError.proxySessionExpired {
            return false
        } catch {
            return true
        }
    }

    /// Opens the socket again, unless the session is ending or the task that asked was cancelled.
    private func restartGateway() async {
        guard startTask != nil, !isEnding, !Task.isCancelled else { return }
        await gateway.start()
    }

    // MARK: Sign-in proxy

    /// The dashboard client reports that the proxy took over (`lapsed`) or that the gateway answers again.
    func proxyChanged(lapsed: Bool) {
        guard lapsed != proxyLapsed else { return }
        proxyLapsed = lapsed
        showsProxyPrompt = lapsed
    }

    /// Signs in to the proxy again (a sheet with the proxy's own page); the account is untouched.
    func signInToProxy() async {
        guard !isSigningInToProxy, let proxySignIn else { return }
        isSigningInToProxy = true
        showsProxyPrompt = false
        await proxySignIn()
        isSigningInToProxy = false
    }

    /// New proxy cookies are in place: the socket reconnects and the lists refresh.
    func proxyRenewed() {
        proxyLapsed = false
        showsProxyPrompt = false
        guard startTask != nil else { return }
        reconnectAndRefresh()
    }

    /// Stops the gateway and everything the session owns. What the user took out of a list and could still undo is sent
    /// first (the gateway and the account are still there); then every session-scoped object is stopped and the dashboard
    /// client is closed, so nothing reaches the old server afterwards, and the server's cached lists leave the disk.
    func end() async {
        isEnding = true
        await voice.endActive()
        // The warm-up's requests stop first (it is cancelled and waited for: nothing it still had to ask goes out later).
        warmUpTask?.cancel()
        await warmUpTask?.value
        warmUpTask = nil
        await chatList.undoWindow.flush()
        await cron.undoWindow.flush()
        connectionTask?.cancel()
        connectionTask = nil
        NotificationTokenHub.shared.onToken = nil
        for object in scoped { await object.stop() }
        // Whatever still slipped through (a task that was started but only runs now, a screen's own request) finds the
        // client closed: no request reaches the old server from here on.
        dashboard.close()
        transcripts.removeAll()
        positions.removeAll()
        await startTask?.value
        startTask = nil
        await gateway.stop()
        await cache?.wipe()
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
        agentScreens.page(named: name) {
            let page = AgentPageViewModel(
                name: name, gateway: gateway, dashboard: dashboard, bots: bots, catalog: models, filter: modelFilter
            )
            page.onModelChanged = { [weak self] in
                guard let self, name == "default" else { return }
                sessionTasks.run { await self.settings.load() }
            }
            page.onDeleted = { [weak self] name in self?.agentWasDeleted(name) }
            return page
        }
    }

    /// The memory screen of agent `name` (created on first use).
    func memoryModel(for name: String) -> MemoryViewModel {
        agentScreens.memory(for: name) { MemoryViewModel(name: name, memory: memory) }
    }

    /// Nothing about a deleted agent stays: its page, row, cached chats and model catalog go, the lists refetch.
    private func agentWasDeleted(_ name: String) {
        agentScreens.forget(name)
        bots.forget(name)
        transcripts.remove(profile: name)
        positions.forget(profile: name)
        models.forget(profile: name)
        sessionTasks.run { [bots, chatList] in
            await bots.refresh()
            chatList.requestRefresh()
        }
    }
}
