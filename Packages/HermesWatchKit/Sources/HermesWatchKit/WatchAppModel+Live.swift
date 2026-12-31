import Foundation
import HermesCore
import HermesGateway
import HermesNetworking
import HermesVoice
#if canImport(WidgetKit)
import WidgetKit
#endif

/// What `WatchAppModel` keeps that no view reads: the account and its services, the tasks that follow them and the caches.
@MainActor
final class WatchLiveState {
    struct PhotoEntry {
        /// The `hermes-bots` revision the photo was made from.
        var revision: Int
        /// `nil`: the agent has no photo (a generated face, or the picture could not be read).
        var data: Data?
    }

    let accountStore: any AccountStoring = KeychainAccountStore(service: "xyz.kuvshynov.hermes.watch.account")
    var started = false
    var account: Account?
    var dashboard: DashboardClient?
    var gateway: GatewayClient?
    var gatewayState: GatewayConnectionState = .disconnected
    /// How the Watch gets a new access token: it asks the iPhone (nil: it cannot, so a refused token ends the session).
    var renewTokens: DashboardClient.TokenRenewal?
    var connectionTasks: [Task<Void, Never>] = []
    var refreshTask: Task<Void, Never>?
    var chatsTask: Task<Void, Never>?
    var writeTask: Task<Void, Never>?
    /// The agent the user picked for new chats (the hand-off's stands in while this is `nil`).
    var userNewChatProfile: String?
    var handoffProfile: String?
    /// The iPhone's id with the server's plugin (`WatchHandoff.deviceID`).
    var phoneDeviceID: String?
    var sentReporter: WatchSentReporter?
    var photos: [String: PhotoEntry] = [:]
    var modelProviders: [String: String] = [:]
    var modelsLoadedAt: Date?
    var run: WatchVoiceRun?
    /// The previous voice session's teardown: a new one starts after it (one microphone, one audio engine).
    var teardown: Task<Void, Never>?
    var lastApprovalID: String?
    /// Ends a voice chat left waiting for an approval answer.
    var approvalTask: Task<Void, Never>?
    /// The app is on screen (active, wrist up).
    var visible = true
    /// The newest meter level the voice screen follows, and whether it arrived since the last waveform tick.
    var level: Float = 0
    var levelFresh = false
    var waveformTask: Task<Void, Never>?
    /// What the complications draw, as last published.
    var shelf: [ShelfItem] = []
    var shelfTask: Task<Void, Never>?

    struct ShelfItem: Equatable {
        var profile: String
        var title: String
        var look: AgentLook
    }
    #if os(watchOS)
    var receiver: WatchConnectivityReceiver?
    #endif
}

// MARK: - Launch

extension WatchAppModel {
    static let fallbackAgent = WatchAgent(
        profile: "default", title: "Hermes", look: AgentLook(seed: "default", name: "Hermes", isHermes: true)
    )

    /// Call once at launch: restores the settings, the account and the last lists (all synchronously, so the first frame is the
    /// final one), listens for the iPhone's hand-off and connects.
    public func start() {
        guard demoScreen == nil, !live.started else { return }
        live.started = true
        let stored = WatchStorage.loadSettings()
        live.userNewChatProfile = stored.newChatProfile
        live.handoffProfile = WatchStorage.loadHandoffProfile()
        live.phoneDeviceID = WatchStorage.loadPhoneDeviceID()
        settings = stored
        applyHandoffProfile()
        if var account = try? live.accountStore.load() {
            // A copy stored by an earlier build holds the iPhone's refresh token; using it would get the sign-in revoked.
            if account != account.withoutRefreshToken {
                account = account.withoutRefreshToken
                try? live.accountStore.save(account)
            }
            live.account = account
            connection = .signedIn
            if let snapshot = WatchStorage.loadSnapshot(), snapshot.server == account.server.description {
                restore(snapshot)
            }
        }
        loadVoices()
        activateWatchConnectivity()
        if let account = live.account { connect(account) }
    }

    private func restore(_ snapshot: WatchSnapshot) {
        agents = snapshot.agents
        for agent in snapshot.agents {
            live.photos[agent.profile] = WatchLiveState.PhotoEntry(
                revision: snapshot.photoRevisions[agent.profile] ?? -2, data: agent.look.photo
            )
        }
        recentChats = snapshot.chats.map { chat in
            WatchChat(
                key: chat.key, title: chat.title, agent: agent(forProfile: chat.profile), lastActive: chat.lastActive,
                waitingForYou: chat.waitingForYou
            )
        }
        models = snapshot.models
        live.modelProviders = snapshot.modelProviders
    }

    /// The installed voices speaking the device's language, off the main actor (listing them loads the voice catalogue).
    private func loadVoices() {
        let language = Locale.current.identifier(.bcp47)
        Task { [weak self] in
            let found = await WatchVoices.installed(language: language)
            guard let self else { return }
            voices = [WatchVoiceChoice.system] + found
        }
    }

    private func activateWatchConnectivity() {
        #if os(watchOS)
        let receiver = WatchConnectivityReceiver { [weak self] handoff in
            Task { @MainActor in self?.receive(handoff: handoff) }
        }
        live.receiver = receiver
        live.renewTokens = { [weak receiver] stale in
            guard let receiver else { throw WatchRenewalError.phoneUnreachable }
            return try await receiver.renewTokens(replacing: stale.accessToken)
        }
        receiver.activate()
        #endif
    }
}

/// Voices are listed off the main actor.
enum WatchVoices {
    @concurrent
    static func installed(language: String) async -> [WatchVoiceChoice] {
        SystemSpeech.availableVoices(language: language).map { WatchVoiceChoice(identifier: $0.identifier, name: $0.name) }
    }
}

// MARK: - Hand-off and account

extension WatchAppModel {
    /// What the iPhone handed over: the account (a different one replaces ours, none signs us out) and its agent for new chats.
    func receive(handoff: WatchHandoff) {
        guard demoScreen == nil else { return }
        live.handoffProfile = handoff.newChatProfile
        WatchStorage.save(handoffProfile: handoff.newChatProfile)
        if let deviceID = handoff.deviceID {
            live.phoneDeviceID = deviceID
            WatchStorage.save(phoneDeviceID: deviceID)
        }
        applyHandoffProfile()

        // The hand-off holds no refresh token: the Watch asks the iPhone for a new access token when its own runs out.
        let incoming = WatchStorage.digest(of: handoff.account)
        let previous = WatchStorage.loadAccountDigest()
        WatchStorage.save(accountDigest: incoming)
        if let account = handoff.account {
            if incoming != previous || live.account == nil { adopt(account) }
        } else if live.account != nil {
            try? live.accountStore.clear()
            signOut()
        }
    }

    /// The hand-off's agent stands in for new chats until the user picks one here.
    private func applyHandoffProfile() {
        guard live.userNewChatProfile == nil, settings.newChatProfile != live.handoffProfile else { return }
        settings.newChatProfile = live.handoffProfile
    }

    private func adopt(_ account: Account) {
        guard live.account != account else { return }
        if live.account?.server == account.server {
            // New tokens of the same server: a running chat and the socket stay; the client takes the newer access token.
            try? live.accountStore.save(account)
            live.account = account
            if case let .bearer(tokens) = account.credential, let dashboard = live.dashboard {
                Task { await dashboard.adopt(newer: tokens) }
            }
            return
        }
        if live.account?.server != account.server {
            agents = []
            recentChats = []
            models = []
            live.photos = [:]
            live.modelProviders = [:]
            live.modelsLoadedAt = nil
        }
        try? live.accountStore.save(account)
        connect(account)
    }

    /// The app is on screen (active, wrist up) or not. Off screen: no waveform work, and without a voice chat no socket.
    /// Back on screen: reconnect when the socket was dropped, else refresh the lists.
    public func setVisible(_ visible: Bool) {
        guard demoScreen == nil, live.visible != visible else { return }
        live.visible = visible
        if !visible {
            live.waveformTask?.cancel()
            live.waveformTask = nil
            if live.run == nil, live.gateway != nil { disconnect() }
        } else if live.run == nil, connection == .signedIn, let account = live.account {
            if live.gateway == nil {
                connect(account)
            } else {
                Task { [weak self] in await self?.refresh() }
            }
        }
    }

    /// The iPhone signed out, or the server ended the Watch's session: back to "Looking for iPhone…".
    func sessionExpired() {
        guard live.account != nil else { return }
        try? live.accountStore.clear()
        signOut()
    }

    private func signOut() {
        endVoice()
        disconnect()
        live.account = nil
        live.photos = [:]
        live.modelProviders = [:]
        live.modelsLoadedAt = nil
        connection = .lookingForPhone
        agents = []
        recentChats = []
        models = []
        publishShelf()
        let previous = live.writeTask
        live.writeTask = Task.detached(priority: .utility) {
            await previous?.value
            WatchStorage.eraseSnapshot()
        }
    }

    /// Builds the services of `account` and follows them.
    private func connect(_ account: Account) {
        endVoice()
        disconnect()
        live.account = account
        let expired: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.sessionExpired() }
        }
        let dashboard = DashboardClient(
            account: account, store: live.accountStore,
            onProxySessionChange: { lapsed in if lapsed { expired() } },
            renewTokens: live.renewTokens,
            onSessionExpired: expired
        )
        let gateway = GatewayClient(connectionRequest: { try await dashboard.gatewayConnectionRequest() })
        live.dashboard = dashboard
        live.gateway = gateway
        connection = .signedIn

        let states = gateway.connectionStates()
        let events = gateway.events()
        let requests = gateway.serverRequests()
        live.connectionTasks = [
            Task { [weak self] in
                for await state in states {
                    guard let self else { return }
                    live.gatewayState = state
                    switch state {
                    case .connected:
                        if live.run == nil { Task { [weak self] in await self?.refresh() } }
                    case .failed: sessionExpired()
                    case .disconnected, .connecting, .reconnecting: break
                    }
                }
            },
            Task { [weak self] in
                for await event in events {
                    guard let self else { return }
                    if case .sessionsChanged = event.kind { scheduleChatsRefresh() }
                }
            },
            Task { [weak self] in
                for await _ in requests {
                    guard let self else { return }
                    scheduleChatsRefresh()
                }
            },
        ]
        Task { await gateway.start() }
    }

    private func disconnect() {
        for task in live.connectionTasks { task.cancel() }
        live.connectionTasks = []
        live.refreshTask?.cancel()
        live.refreshTask = nil
        live.chatsTask?.cancel()
        live.chatsTask = nil
        let gateway = live.gateway
        Task { await gateway?.stop() }
        live.dashboard?.close()
        live.gateway = nil
        live.dashboard = nil
        live.gatewayState = .disconnected
    }
}

// MARK: - Lists

extension WatchAppModel {
    /// Reloads the agents, the recent chats and (now and then) the model list. Concurrent callers share one load.
    public func refresh() async {
        guard demoScreen == nil, connection == .signedIn, live.gateway != nil else { return }
        if let running = live.refreshTask {
            await running.value
            return
        }
        let task = Task { await performRefresh() }
        live.refreshTask = task
        await task.value
        if live.refreshTask == task { live.refreshTask = nil }
    }

    private func performRefresh() async {
        guard let gateway = live.gateway, let dashboard = live.dashboard else { return }
        await gateway.reconnectNow()
        let wantsModels = live.modelsLoadedAt.map { Date().timeIntervalSince($0) > 600 } ?? true
        let profile = ProfileScope.normalized(settings.newChatProfile)
        async let fetchedBots: [BotProfile]? = try? await gateway.listBots()
        async let fetchedPage: SessionPage? = try? await dashboard.listSessions(profile: ProfileScope.all, limit: 60, offset: 0)
        async let fetchedActive: [ActiveSession]? = try? await gateway.activeSessions()
        async let fetchedOptions: ModelOptions? = Self.modelOptions(dashboard, profile: profile, wanted: wantsModels)
        let (bots, page, active, options) = await (fetchedBots, fetchedPage, fetchedActive, fetchedOptions)
        guard live.gateway === gateway, !Task.isCancelled else { return }
        var changed = false
        if let options, applyModels(options) { changed = true }
        if let bots, publish(bots: bots) { changed = true }
        if let page, publish(page: page, active: active) { changed = true }
        if changed { persistSnapshot() }
        if let bots { await loadPhotos(for: bots, gateway: gateway) }
    }

    nonisolated private static func modelOptions(_ dashboard: DashboardClient, profile: String?, wanted: Bool) async -> ModelOptions? {
        guard wanted else { return nil }
        return try? await dashboard.modelOptions(profile: profile)
    }

    /// Only the recent chats (a `sessions.changed` push, a new request).
    func refreshChats() async {
        guard demoScreen == nil, let gateway = live.gateway, let dashboard = live.dashboard else { return }
        async let fetchedPage: SessionPage? = try? await dashboard.listSessions(profile: ProfileScope.all, limit: 60, offset: 0)
        async let fetchedActive: [ActiveSession]? = try? await gateway.activeSessions()
        let (page, active) = await (fetchedPage, fetchedActive)
        guard live.gateway === gateway, let page else { return }
        if publish(page: page, active: active) { persistSnapshot() }
    }

    func scheduleChatsRefresh() {
        // During a voice chat Home is not shown: one refresh runs when it ends.
        guard live.chatsTask == nil, live.run == nil else { return }
        live.chatsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            live.chatsTask = nil
            await refreshChats()
        }
    }

    // MARK: Agents

    /// The agent with this profile name (`nil`, `""` and `"default"` are the default agent); one that is not known (yet) is drawn
    /// from its name.
    func agent(forProfile profile: String?) -> WatchAgent {
        let wanted = ProfileScope.normalized(profile)
        if let known = agents.first(where: { ProfileScope.normalized($0.profile) == wanted }) { return known }
        guard let wanted else { return Self.fallbackAgent }
        return WatchAgent(profile: wanted, title: wanted, look: AgentLook(seed: wanted, name: wanted))
    }

    @discardableResult
    private func publish(bots: [BotProfile]) -> Bool {
        let visible = bots.filter { $0.meta?.hidden != true }
        let primary = visible.filter { $0.isDefault }
        let others = visible.filter { !$0.isDefault }.sorted { left, right in
            let (a, b) = (left.activity ?? .distantPast, right.activity ?? .distantPast)
            return a == b ? left.title.localizedStandardCompare(right.title) == .orderedAscending : a > b
        }
        let ordered = primary + others
        let names = Set(ordered.map(\.name))
        for name in live.photos.keys where !names.contains(name) { live.photos[name] = nil }
        for bot in ordered where !Self.hasPhoto(bot) { live.photos[bot.name] = nil }
        return publish(agents: ordered.map(makeAgent))
    }

    @discardableResult
    private func publish(agents built: [WatchAgent]) -> Bool {
        guard built != agents else { return false }
        agents = built
        // Chats carry their agent's look: they follow a change (a photo that arrived, a rename).
        let remapped = recentChats.map { chat -> WatchChat in
            var chat = chat
            chat.agent = agent(forProfile: chat.key.profile)
            return chat
        }
        if remapped != recentChats { recentChats = remapped }
        publishShelf()
        return true
    }

    private func makeAgent(from bot: BotProfile) -> WatchAgent {
        let meta = bot.meta
        let photo = Self.hasPhoto(bot) ? live.photos[bot.name]?.data : nil
        // The primary profile, uncustomised, is Hermes itself.
        let look = AgentLook(
            seed: bot.name, name: bot.title, shapeWire: meta?.shape, colorHex: Self.hex(meta?.color), emoji: meta?.emoji,
            isHermes: bot.name == "default" && meta?.custom != true, photo: photo
        )
        return WatchAgent(profile: bot.name, title: bot.title, model: bot.model, look: look)
    }

    /// The agent may have a picture: a custom photo, or a server-side picture that is not a shape. Never decodes it.
    private static func hasPhoto(_ bot: BotProfile) -> Bool {
        bot.meta?.image?.hasPrefix("data:") == true || (bot.hasAvatar && bot.meta?.imageKind != "shape")
    }

    /// `#RRGGBB` of a stored CSS colour (`#RGB` is widened); anything else leaves the colour to the default.
    private static func hex(_ css: String?) -> String? {
        guard var value = css?.trimmingCharacters(in: .whitespaces), value.hasPrefix("#") else { return nil }
        value.removeFirst()
        if value.count == 3 { value = value.map { "\($0)\($0)" }.joined() }
        guard value.count == 6, value.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + value.uppercased()
    }

    /// Fetches and downsamples the photos that are new or changed, one at a time, and shows them in place.
    private func loadPhotos(for bots: [BotProfile], gateway: GatewayClient) async {
        let pending = bots.filter { bot in
            Self.hasPhoto(bot) && bot.meta?.hidden != true && live.photos[bot.name]?.revision != (bot.metaRevision ?? -1)
        }
        guard !pending.isEmpty else { return }
        for bot in pending.prefix(16) {
            guard live.gateway === gateway, !Task.isCancelled else { return }
            let revision = bot.metaRevision ?? -1
            var source = WatchPhoto.embeddedImage(in: bot)
            if source == nil {
                do {
                    source = try await gateway.botAvatar(profile: bot.name)
                } catch {
                    continue  // asked again at the next refresh
                }
            }
            var photo: Data?
            if let source, bot.meta?.imageKind == "photo" || !WatchPhoto.isFaceRaster(source) {
                photo = await WatchPhoto.thumbnail(from: source)
            }
            live.photos[bot.name] = WatchLiveState.PhotoEntry(revision: revision, data: photo)
        }
        let visible = bots.filter { $0.meta?.hidden != true }
        publish(agents: agents.compactMap { agent in
            visible.first { $0.name == agent.profile }.map(makeAgent)
        })
        persistSnapshot()
    }

    // MARK: Chats

    @discardableResult
    private func publish(page: SessionPage, active: [ActiveSession]?) -> Bool {
        let waiting: Set<String> = if let active {
            Set(active.filter(\.isAwaitingInput).map(\.storedID))
        } else {
            Set(recentChats.filter(\.waitingForYou).map(\.key.id))
        }
        let rows = page.sessions
            .filter { !$0.hidden && !$0.archived }
            .sorted { ($0.lastActive ?? $0.startedAt ?? .distantPast) > ($1.lastActive ?? $1.startedAt ?? .distantPast) }
        let chats = rows.prefix(20).map { row in
            WatchChat(
                key: SessionKey(row), title: Self.title(of: row), agent: agent(forProfile: row.profile),
                lastActive: row.lastActive ?? row.startedAt, waitingForYou: waiting.contains(row.id)
            )
        }
        guard chats != recentChats else { return false }
        recentChats = chats
        return true
    }

    static func title(of session: SessionSummary) -> String {
        for text in [session.title, session.preview] {
            if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return String(localized: "Untitled session", bundle: .module)
    }

    // MARK: Models

    private func applyModels(_ options: ModelOptions) -> Bool {
        var list: [String] = []
        var providers: [String: String] = [:]
        func add(_ model: String, provider: String?) {
            guard !model.isEmpty, !list.contains(model) else { return }
            list.append(model)
            if let provider { providers[model] = provider }
        }
        if let model = options.model { add(model, provider: options.provider) }
        for provider in options.authenticatedProviders {
            let names = provider.featuredModels.isEmpty ? Array(provider.models.prefix(8)) : provider.featuredModels
            for model in names { add(model, provider: provider.slug) }
        }
        for agent in agents { if let model = agent.model { add(model, provider: nil) } }
        let trimmed = Array(list.prefix(30))
        live.modelsLoadedAt = Date()
        guard trimmed != models || providers != live.modelProviders else { return false }
        models = trimmed
        live.modelProviders = providers
        return true
    }

    // MARK: Persistence

    func persistSnapshot() {
        guard demoScreen == nil, let account = live.account else { return }
        let snapshot = WatchSnapshot(
            server: account.server.description,
            agents: agents,
            photoRevisions: live.photos.mapValues(\.revision),
            chats: recentChats.map {
                WatchSnapshot.Chat(
                    key: $0.key, title: $0.title, profile: $0.agent.profile, lastActive: $0.lastActive,
                    waitingForYou: $0.waitingForYou
                )
            },
            models: models,
            modelProviders: live.modelProviders
        )
        let previous = live.writeTask
        live.writeTask = Task.detached(priority: .utility) {
            await previous?.value
            WatchStorage.write(snapshot)
        }
    }

    /// Saved and reloaded only when what the complications draw (profile, title, look) changed; encoded off the main actor.
    private func publishShelf() {
        let projection = agents.map { WatchLiveState.ShelfItem(profile: $0.profile, title: $0.title, look: $0.look) }
        guard projection != live.shelf else { return }
        live.shelf = projection
        let shelf = agents
        let previous = live.shelfTask
        live.shelfTask = Task.detached(priority: .utility) {
            await previous?.value
            WatchAgentShelf.save(shelf)
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: WatchAgentShelf.widgetKind)
            #endif
        }
    }
}

// MARK: - Settings

extension WatchAppModel {
    public func setNewChatAgent(_ profile: String) {
        live.userNewChatProfile = profile
        settings.newChatProfile = profile
        persistSettings()
    }

    public func setNewChatModel(_ model: String?) {
        settings.newChatModel = model
        persistSettings()
    }

    public func setSpokenReplies(_ replies: WatchSpokenReplies) {
        settings.spokenReplies = replies
        persistSettings()
    }

    public func setVoice(_ identifier: String?) {
        settings.voiceIdentifier = identifier
        persistSettings()
    }

    public func setSpeakingSpeed(_ speed: WatchSpeakingSpeed) {
        settings.speakingSpeed = speed
        persistSettings()
    }

    public func setApproveByVoice(_ enabled: Bool) {
        settings.approveByVoice = enabled
        persistSettings()
    }

    /// Only the user's own picks are kept: the hand-off's agent is read from the iPhone again.
    private func persistSettings() {
        guard demoScreen == nil else { return }
        var stored = settings
        stored.newChatProfile = live.userNewChatProfile
        WatchStorage.save(stored)
    }
}
