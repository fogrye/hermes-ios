import Foundation
import HermesCore
import Observation
import UIKit

/// Shows every turn this app watches as a Live Activity (Lock Screen and Dynamic Island) and lets the user answer an
/// approval from there.
///
/// **What it can and cannot do without a push relay.** ActivityKit starts activities only for an app in front, and
/// updates them only from a running process: the activity starts while the app is showing (a turn that has run
/// `startDelay`, or at once as the user leaves while one runs), the app keeps updating it while it is open or in the
/// short background time `beginBackgroundTask` grants, and ends it when the turn ends. Past that the process is
/// suspended, the socket dies and the activity freezes (it shows "Updates paused" and its timer keeps counting) until
/// the app is opened again, when `reconcile()` asks the server what became of each turn. A turn that another client
/// started cannot get an activity. Fully remote updates need APNs, i.e. a push relay (README, `hermes-push-design.md`).
@MainActor
final class LiveActivityCoordinator {
    /// How a chat is named and drawn.
    struct Identity: Equatable {
        var title: String
        var agentName: String
        var avatarFile: String?
        /// Agent the chat belongs to; `nil` for the default one.
        var profile: String?
    }

    enum AnswerOutcome: Equatable {
        case answered
        /// The server no longer waits for it (answered elsewhere, timed out, withdrawn).
        case alreadyAnswered
        /// Not answerable from outside the app (`LockScreenApprovalPolicy`).
        case needsApp
        case unavailable
    }

    /// Activities at once; ActivityKit allows five per app and the Dynamic Island shows two.
    static let maxActivities = 3
    /// A finished activity stays until its chat is opened, at most this long (ActivityKit keeps no ended one longer).
    static let finishedLinger: TimeInterval = 4 * 3600

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored let host: any ActivityHosting
    /// Registers this app's activities with the server's Live Activity plugin, so they keep updating while it is suspended.
    let serverPush: LiveActivityPushRegistry
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let identity: @MainActor (_ storedID: String?, _ title: String?) -> Identity
    @ObservationIgnored private let storedIDLookup: @MainActor (_ runtimeID: String) -> String?
    @ObservationIgnored private let backgroundTasks: any BackgroundTasking
    @ObservationIgnored let sleep: Sleep
    /// ActivityKit starts activities only for an app that is not in the background (inactive, while it is leaving, counts).
    @ObservationIgnored private let canStart: @MainActor () -> Bool
    @ObservationIgnored let now: @Sendable () -> Date
    /// A turn must have run this long before the activity starts (short turns would only flash).
    @ObservationIgnored private let startDelay: Duration
    @ObservationIgnored private let minUpdateInterval: TimeInterval
    /// How long an activity may go without an update before the system marks it stale.
    @ObservationIgnored private let staleAfter: TimeInterval
    /// Activities whose turn ended while the app was away and which the server's push is to finish (by id, with what the app
    /// would show): looked at again when the app is back.
    @ObservationIgnored var leftToServer: [String: TurnActivityAttributes.ContentState] = [:]

    @ObservationIgnored private var tracker = TurnTracker()
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored var activityByRuntime: [String: String] = [:]
    @ObservationIgnored var lastShown: [String: TurnActivityAttributes.ContentState] = [:]
    @ObservationIgnored var lastUpdate: [String: Date] = [:]
    @ObservationIgnored var updateChains: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var flushTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var startTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var storedByRuntime: [String: String] = [:]
    @ObservationIgnored private var titleByRuntime: [String: String] = [:]
    @ObservationIgnored var notices: [String: String] = [:]
    @ObservationIgnored private var answering: Set<String> = []
    @ObservationIgnored var isActive: Bool
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    /// The gateway socket is up. While it is down the heartbeat stays quiet, so an activity that cannot be updated
    /// goes stale on its own instead of being kept fresh by a process that knows nothing new.
    @ObservationIgnored private var isConnected = true
    @ObservationIgnored private(set) var isReconciling = false
    @ObservationIgnored private var adoption: Task<Void, Never>?
    /// The reconcile and adoption that follow the app becoming active again (one per return to the foreground).
    @ObservationIgnored private var sceneTasks: [UUID: Task<Void, Never>] = [:]
    /// Follows each activity's push token while it lives.
    @ObservationIgnored var tokenTasks: [String: Task<Void, Never>] = [:]
    /// Loads what naming and attributing a chat needs when nothing knows it yet (cold start); set by the composition root.
    @ObservationIgnored var prepareIdentity: @MainActor (_ storedID: String) async -> Void = { _ in }
    /// A voice conversation in a chat shows its own activity: that chat's turns get none (runtime id). Set by the composition root.
    @ObservationIgnored var suppresses: @MainActor (_ runtimeID: String) -> Bool = { _ in false }
    /// The server's notification alerts for this phone (it is registered with the plugin): activities then change silently.
    /// Set by the composition root.
    @ObservationIgnored var serverAlerts: @MainActor () -> Bool = { false }
    /// Chats this phone sent into whose turn has not ended yet: only those turns are this phone's to alert about.
    @ObservationIgnored private var phoneSent: Set<String> = []
    /// The chats in front of the user (stored session ids). Set by the composition root.
    @ObservationIgnored var chatsInFront: @MainActor () -> [String] = { [] }
    /// An approval was answered from outside the app (or found already answered): `(request id, stored session id)`.
    @ObservationIgnored var onAnswered: ((_ requestID: String, _ storedID: String) -> Void)?

    init(
        gateway: any GatewayServicing,
        host: any ActivityHosting,
        preferences: Preferences,
        isActive: Bool = UIApplication.shared.applicationState == .active,
        canStart: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState != .background },
        backgroundTasks: any BackgroundTasking = UIApplicationBackgroundTasks(),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping @Sendable () -> Date = Date.init,
        startDelay: Duration = .seconds(8),
        minUpdateInterval: TimeInterval = 1,
        staleAfter: TimeInterval = 150,
        serverPush: LiveActivityPushRegistry = LiveActivityPushRegistry(),
        storedIDLookup: @escaping @MainActor (String) -> String? = { _ in nil },
        identity: @escaping @MainActor (String?, String?) -> Identity
    ) {
        self.gateway = gateway
        self.host = host
        self.preferences = preferences
        self.isActive = isActive
        self.canStart = canStart
        self.backgroundTasks = backgroundTasks
        self.sleep = sleep
        self.now = now
        self.startDelay = startDelay
        self.minUpdateInterval = minUpdateInterval
        self.staleAfter = staleAfter
        self.storedIDLookup = storedIDLookup
        self.identity = identity
        self.serverPush = serverPush
    }

    /// Whether activities are wanted and allowed right now (Settings toggle and the system's switch).
    var isEnabled: Bool { preferences.liveActivitiesEnabled && host.areActivitiesEnabled }

    /// A message left this phone for the chat.
    func messageSent(storedID: String) {
        phoneSent.insert(storedID)
    }

    /// One alert per approval or question: the server's notification where this phone is registered for it, else the
    /// activity's own, if the switch is on, for a turn this phone started whose chat is not in front.
    private func mayAlert(_ runtime: String) -> Bool {
        guard !serverAlerts(), preferences.notificationEvents.needsInput, let stored = storedID(of: runtime),
              phoneSent.contains(stored) else { return false }
        return !(isActive && chatsInFront().contains(stored))
    }

    /// Turns that currently have an activity (for tests).
    var activityCount: Int { activityByRuntime.count }

    // MARK: Lifecycle

    /// Starts listening and adopts activities a previous process left behind. Idempotent.
    func start() {
        guard tasks.isEmpty else { return }
        let events = gateway.events()
        let requests = gateway.serverRequests()
        let states = gateway.connectionStates()
        tasks = [
            Task { [weak self] in
                for await event in events { self?.receive(event) }
            },
            Task { [weak self] in
                for await request in requests { self?.receive(request) }
            },
            Task { [weak self] in
                var previous: GatewayConnectionState?
                for await state in states {
                    guard let self else { return }
                    isConnected = state == .connected
                    // The socket is back after a drop (server restart, lost network): a turn this coordinator still shows
                    // may have died with the old connection, and nothing else would ever tell the activity.
                    if state == .connected, let previous, previous != .connected { await reconcile(reconnect: false) }
                    previous = state
                    if state == .connected { Task { [serverPush] in await serverPush.probe() } }
                }
            },
        ]
        serverPush.setForeground(isActive)
        serverPush.setPushToStartWanted(isEnabled)
        let pushToStartTokens = host.pushToStartTokens()
        let appearances = host.activityAppearances()
        tasks += [
            Task { [weak self] in
                for await token in pushToStartTokens { self?.serverPush.pushToStartToken(token) }
            },
            // An activity a push started while the app was suspended shows up here once the app wakes.
            Task { [weak self] in
                for await id in appearances { self?.activityAppeared(id) }
            },
            Task { [weak self] in await self?.serverPush.probe(force: true) },
        ]
        observePreference()
        adoption = Task { [weak self] in
            await self?.adoptLeftovers()
            await self?.adoptRunningSessions()
        }
    }

    /// Sign-out: every activity goes at once.
    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        adoption?.cancel()
        adoption = nil
        sceneTasks.values.forEach { $0.cancel() }
        sceneTasks = [:]
        onAnswered = nil
        await endEverything(dismissAt: nil)
    }

    func scenePhaseChanged(isActive newValue: Bool) {
        guard newValue != isActive else { return }
        isActive = newValue
        if newValue {
            endBackgroundTask()
            serverPush.setForeground(true)
            settleLeftToServer()
            for stored in chatsInFront() { chatOpened(stored) }
            let id = UUID()
            sceneTasks[id] = Task {
                await serverPush.probe()
                await reconcile()
                await adoptRunningSessions()
                sceneTasks[id] = nil
            }
        } else {
            serverPush.setForeground(false)
            announceLeaving()
            startDueActivities()
            beginBackgroundTaskIfNeeded()
        }
    }

    /// Follows the two Settings switches that change what the activities show: whether there are any, and whether they name
    /// tools (flipping that one rewrites the step of every running activity at once).
    private func observePreference() {
        withObservationTracking {
            _ = preferences.liveActivitiesEnabled
            _ = preferences.showToolActivity
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.tasks.isEmpty else { return }
                if self.isEnabled { self.serverPush.setPushToStartWanted(true) }
                if self.preferences.liveActivitiesEnabled { self.startDueActivities() } else { await self.endEverything(dismissAt: nil) }
                for runtime in self.activityByRuntime.keys { self.publish(runtime, force: true) }
                self.observePreference()
            }
        }
    }

    // MARK: Fed by the gateway

    func receive(_ event: GatewayEvent) {
        if case let .sessionTitle(stored, title) = event.kind, let runtime = event.sessionID, !runtime.isEmpty {
            if let stored { storedByRuntime[runtime] = stored }
            if !title.isEmpty { titleByRuntime[runtime] = title }
            if tracker.turn(runtimeID: runtime) != nil { publish(runtime) }
        }
        let date = now()
        let change = tracker.apply(event, now: date)
        // Anything but a request change moves the turn on: a note such as "Allowed once" has served its time.
        if case let .updated(runtime)? = change, !isRequestOnly(event) { notices[runtime] = nil }
        handle(change)
    }

    func receive(_ request: ServerRequest) {
        handle(tracker.apply(request, now: now()))
    }

    /// The chat screen (or this coordinator) answered the request: the activity goes back to working.
    func requestResolved(id: String) {
        handle(tracker.resolve(requestID: id))
    }

    /// `session.resume` listed what the server still waits on (called by `AwaitingInput`); `turnStartedAt` is the gateway's
    /// start of the turn it runs, which the activity counts from like the chat does.
    func requestsReplaced(runtimeID: String, storedID: String, with open: [ServerRequest], turnStartedAt: Date? = nil) {
        storedByRuntime[runtimeID] = storedID
        if let turnStartedAt { tracker.anchor(runtimeID: runtimeID, startedAt: turnStartedAt, now: now()) }
        if tracker.turn(runtimeID: runtimeID) == nil {
            // A turn that waits for an answer started before this socket attached (another client, or before a relaunch).
            if !open.isEmpty { handle(tracker.adopt(runtimeID: runtimeID, startedAt: turnStartedAt, now: now(), requests: open)) }
        } else {
            handle(tracker.replaceRequests(runtimeID: runtimeID, with: open))
        }
    }

    private func isRequestOnly(_ event: GatewayEvent) -> Bool {
        switch event.kind {
        case .requestCancelled, .approvalCancelled: true
        default: false
        }
    }

    private func handle(_ change: TurnTracker.Change?) {
        guard let change else { return }
        switch change {
        case let .started(runtime):
            if tracker.turn(runtimeID: runtime)?.request != nil {
                startTasks[runtime] = Task { [weak self] in await self?.startActivity(runtime) }
            } else {
                scheduleStart(runtime)
                // The stored id is what a tap opens and an answer needs: ask for it while the app is still in front.
                Task { [weak self] in
                    guard let self, storedID(of: runtime) == nil else { return }
                    await learnSessions()
                }
            }
        case let .updated(runtime):
            if activityByRuntime[runtime] != nil {
                publish(runtime, alerting: true)
            } else if tracker.turn(runtimeID: runtime)?.request != nil {
                // A question cannot wait for the delay.
                startTasks[runtime]?.cancel()
                startTasks[runtime] = Task { [weak self] in await self?.startActivity(runtime) }
            }
        case let .finished(runtime, outcome):
            if let stored = storedID(of: runtime) { phoneSent.remove(stored) }
            startTasks[runtime]?.cancel()
            startTasks[runtime] = nil
            Task { await finishActivity(runtime, outcome) }
        }
    }

    // MARK: Starting

    private func scheduleStart(_ runtime: String) {
        guard isEnabled, !suppresses(runtime) else { return }
        startTasks[runtime]?.cancel()
        startTasks[runtime] = Task { [weak self, sleep, startDelay] in
            do { try await sleep(startDelay) } catch { return }
            await self?.startActivity(runtime)
        }
    }

    private func startActivity(_ runtime: String) async {
        guard isEnabled, !suppresses(runtime), canStart(), activityByRuntime[runtime] == nil,
              activityByRuntime.count < Self.maxActivities, tracker.turn(runtimeID: runtime) != nil else { return }
        if storedID(of: runtime) == nil { await learnSessions() }
        if let stored = storedID(of: runtime) { await prepareIdentity(stored) }
        // Re-check what may have changed while the session list was asked.
        guard !Task.isCancelled, activityByRuntime[runtime] == nil, let turn = tracker.turn(runtimeID: runtime) else { return }
        let state = makeState(for: turn).fitted()
        do {
            let id = try host.start(
                attributes: TurnActivityAttributes(startedAt: turn.startedAt), state: state,
                staleDate: now().addingTimeInterval(staleAfter)
            )
            activityByRuntime[runtime] = id
            AppLog.liveActivity.notice("started \(id, privacy: .public): \(state.phase.rawValue, privacy: .public)")
            // The chat's earlier "Finished" is old news next to the turn that runs.
            for old in host.activities where old.id != id && state.chatID != nil && old.state.chatID == state.chatID
                && (!old.isActive || leftToServer[old.id] != nil) {
                leftToServer[old.id] = nil
                remove(old)
            }
            lastShown[runtime] = state
            lastUpdate[runtime] = now()
            trackPush(id, state: state)
            startHeartbeat()
            beginBackgroundTaskIfNeeded()
        } catch {
            AppLog.liveActivity.error("starting the Live Activity failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// `session.active_list` names the stored session of every live one: a new chat's id is known from here.
    private func learnSessions() async {
        guard let sessions = try? await gateway.activeSessions() else { return }
        for session in sessions { storedByRuntime[session.runtimeID] = session.storedID }
    }

    // MARK: Updating

    private func publish(_ runtime: String, alerting: Bool = false, force: Bool = false) {
        guard activityByRuntime[runtime] != nil, let turn = tracker.turn(runtimeID: runtime) else { return }
        let state = makeState(for: turn).fitted()
        let shown = lastShown[runtime]
        guard force || state != shown else { return }
        let alertNow = alerting && !(shown?.phase.needsInput ?? false) && state.phase.needsInput && mayAlert(runtime)
        if !alertNow, !force, let last = lastUpdate[runtime], now().timeIntervalSince(last) < minUpdateInterval {
            scheduleFlush(runtime, after: minUpdateInterval - now().timeIntervalSince(last))
            return
        }
        push(runtime, state, alert: alertNow ? alert(for: state) : nil)
    }

    private func scheduleFlush(_ runtime: String, after seconds: TimeInterval) {
        guard flushTasks[runtime] == nil else { return }
        flushTasks[runtime] = Task { [weak self, sleep] in
            do { try await sleep(.seconds(max(seconds, 0.05))) } catch { return }
            guard let self else { return }
            flushTasks[runtime] = nil
            publish(runtime)
        }
    }

    private func push(_ runtime: String, _ state: TurnActivityAttributes.ContentState, alert: ActivityAlert?) {
        guard let id = activityByRuntime[runtime] else { return }
        AppLog.liveActivity.notice("update \(id, privacy: .public): \(state.phase.rawValue, privacy: .public) \(state.step, privacy: .private)")
        lastShown[runtime] = state
        lastUpdate[runtime] = now()
        serverPush.activity(id: id, state: state, showTools: preferences.showToolActivity)
        let stale = now().addingTimeInterval(staleAfter)
        chain(runtime) { [host] in await host.update(id: id, state: state, staleDate: stale, alert: alert) }
    }

    /// Updates of one activity run one after the other, in the order they were made.
    private func chain(_ runtime: String, _ work: @escaping @MainActor () async -> Void) {
        let previous = updateChains[runtime]
        updateChains[runtime] = Task {
            await previous?.value
            await work()
        }
    }

    private func startHeartbeat() {
        guard heartbeat == nil else { return }
        heartbeat = Task { [weak self, sleep, staleAfter] in
            while !Task.isCancelled {
                do { try await sleep(.seconds(staleAfter / 2)) } catch { return }
                guard let self else { return }
                if isConnected { for runtime in activityByRuntime.keys { publish(runtime, force: true) } }
                if activityByRuntime.isEmpty { heartbeat = nil; return }
            }
        }
    }

    private func endEverything(dismissAt: Date?) async {
        tokenTasks.values.forEach { $0.cancel() }
        tokenTasks = [:]
        startTasks.values.forEach { $0.cancel() }
        startTasks = [:]
        flushTasks.values.forEach { $0.cancel() }
        flushTasks = [:]
        heartbeat?.cancel()
        heartbeat = nil
        for activity in host.activities {
            let known = lastShown.first { activityByRuntime[$0.key] == activity.id }?.value ?? activity.state
            await host.end(id: activity.id, state: known, dismissAt: dismissAt)
        }
        activityByRuntime = [:]
        leftToServer = [:]
        lastShown = [:]
        lastUpdate = [:]
        updateChains = [:]
        notices = [:]
        tracker.removeAll()
        endBackgroundTask()
        await serverPush.clear()
    }

    // MARK: Server pushes

    /// The activity's identity and push token go to the server's plugin; a token that rotates goes again.
    private func trackPush(_ id: String, state: TurnActivityAttributes.ContentState) {
        serverPush.activity(id: id, state: state, showTools: preferences.showToolActivity)
        guard tokenTasks[id] == nil else { return }
        let tokens = host.pushTokens(of: id)
        tokenTasks[id] = Task { [weak self] in
            for await token in tokens { self?.serverPush.token(token, for: id) }
            self?.tokenTasks[id] = nil
        }
    }

    /// An activity appeared that this process did not start (a push opened it): follow its turn like a leftover.
    private func activityAppeared(_ id: String) {
        guard !activityByRuntime.values.contains(id) else { return }
        let previous = adoption
        adoption = Task { [weak self] in
            await previous?.value
            await self?.adoptLeftovers()
        }
    }

    /// The app leaves: the server takes the activities over at once. The call needs the process alive for a moment.
    private func announceLeaving() {
        guard serverPush.availability.isReady else { return }
        let task = backgroundTasks.begin(name: "Hermes presence") {}
        Task { [serverPush, backgroundTasks] in
            await serverPush.announceLeaving()
            if task != .invalid { backgroundTasks.end(task) }
        }
    }

    // MARK: Background time

    /// A turn that runs while the app leaves keeps the socket (and these updates) alive for the short time iOS grants.
    private func beginBackgroundTaskIfNeeded() {
        guard !isActive, backgroundTask == .invalid, !activityByRuntime.isEmpty else { return }
        backgroundTask = backgroundTasks.begin(name: "Hermes turn") { [weak self] in
            self?.backgroundTimeExpired()
        }
    }

    func endBackgroundTaskIfIdle() {
        if activityByRuntime.isEmpty { endBackgroundTask() }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        backgroundTasks.end(backgroundTask)
        backgroundTask = .invalid
    }

    /// The system takes the background time back: the process is about to be suspended and the socket with it.
    /// Say so on the activity instead of leaving a frozen "Thinking".
    private func backgroundTimeExpired() {
        for runtime in activityByRuntime.keys {
            // The server keeps this one fresh through pushes: "Updates paused" would be wrong.
            if let id = activityByRuntime[runtime], serverPush.covers(activityID: id) { continue }
            guard var state = lastShown[runtime], !state.phase.isFinished else { continue }
            state.notice = "Updates paused. Open Hermes to refresh."
            let fitted = state.fitted()
            guard let id = activityByRuntime[runtime] else { continue }
            lastShown[runtime] = fitted
            let stale = now()
            chain(runtime) { [host] in await host.update(id: id, state: fitted, staleDate: stale, alert: nil) }
        }
        let task = backgroundTask
        backgroundTask = .invalid
        // Leave the chains a moment to deliver the last update before the system freezes the process.
        Task { [backgroundTasks] in
            for chain in updateChains.values { await chain.value }
            backgroundTasks.end(task)
        }
    }
}

extension LiveActivityCoordinator {
    // MARK: Reconciling

    /// Back in the foreground (or cold start) or the socket came back after a drop: turns may have ended while the
    /// process slept or the server was away. The server's `session.resume` is the truth about each turn this
    /// coordinator still shows.
    func reconcile(reconnect: Bool = true) async {
        for runtime in Array(activityByRuntime.keys) where tracker.turn(runtimeID: runtime) != nil {
            notices[runtime] = nil
        }
        guard !activityByRuntime.isEmpty || !tracker.turns.isEmpty, !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }
        if reconnect { await gateway.reconnectNow() }
        guard await waitConnected(timeout: .seconds(10)) else { return }
        if tracker.turns.keys.contains(where: { storedID(of: $0) == nil }) { await learnSessions() }
        for (runtime, turn) in tracker.turns {
            guard let stored = storedID(of: runtime) else {
                // Unknown to the server's list too: gone.
                handle(tracker.finish(runtime, .ended))
                continue
            }
            await prepareIdentity(stored)
            let profile = ProfileScope.normalized(identity(stored, titleByRuntime[runtime]).profile)
            guard let live = try? await gateway.resumeSession(storedID: stored, profile: profile) else { continue }
            if live.running || !live.openRequests.isEmpty {
                if live.runtimeID != runtime { storedByRuntime[live.runtimeID] = stored }
                if let started = live.turnStartedAt { tracker.anchor(runtimeID: runtime, startedAt: started, now: now()) }
                handle(tracker.replaceRequests(runtimeID: runtime, with: live.openRequests))
                publish(runtime, force: true)
            } else {
                _ = turn
                handle(tracker.finish(runtime, .ended))
            }
        }
    }

    /// Activities a previous process left on the Lock Screen: the turn they show is looked up and followed, or the
    /// activity ends when the turn is over (or when Live Activities were switched off meanwhile).
    private func adoptLeftovers() async {
        var leftovers = host.activities.filter { activity in
            !activityByRuntime.values.contains(activity.id) && leftToServer[activity.id] == nil
        }
        guard !leftovers.isEmpty else { return }
        guard isEnabled else {
            for activity in leftovers { await host.end(id: activity.id, state: activity.state, dismissAt: nil) }
            return
        }
        // A finished one stays where it is until its chat is opened.
        leftovers.removeAll { !$0.isActive || $0.state.phase.isFinished }
        // The server may be pushing to these (a push opened one, or the app was relaunched): its token goes first, before
        // the gateway is even reachable.
        for activity in leftovers { trackPush(activity.id, state: activity.state) }
        guard await waitConnected(timeout: .seconds(20)) else { return }
        for activity in leftovers {
            guard let stored = activity.state.chatID, !stored.isEmpty,
                  let live = try? await gateway.resumeSession(storedID: stored, profile: ProfileScope.normalized(activity.state.profile)),
                  live.running || !live.openRequests.isEmpty else {
                var final = activity.state
                final.phase = .done
                final.step = "Ended"
                final.symbol = "flag.checkered"
                final.request = nil
                final.notice = nil
                final.duration = max(now().timeIntervalSince(activity.attributes.startedAt), 0)
                await host.end(id: activity.id, state: final, dismissAt: finishedDismissal(of: final.chatID))
                finishPush(activity.id)
                continue
            }
            storedByRuntime[live.runtimeID] = stored
            if !activity.state.chatTitle.isEmpty { titleByRuntime[live.runtimeID] = activity.state.chatTitle }
            handle(tracker.adopt(runtimeID: live.runtimeID, startedAt: activity.attributes.startedAt, requests: live.openRequests))
            startTasks[live.runtimeID]?.cancel()
            startTasks[live.runtimeID] = nil
            activityByRuntime[live.runtimeID] = activity.id
            lastShown[live.runtimeID] = activity.state
            startHeartbeat()
            beginBackgroundTaskIfNeeded()
            publish(live.runtimeID, force: true)
        }
    }

    /// Turns this socket was not attached to when they began (started on another client, or before a relaunch): the
    /// server's `session.active_list` names them, `session.resume` attaches and says whether they still run and what
    /// they wait for. They get an activity like any other turn, so leaving the app while one runs puts it on the Lock Screen.
    func adoptRunningSessions() async {
        AppLog.liveActivity.notice("adopting running sessions: enabled \(self.isEnabled, privacy: .public)")
        guard isEnabled, await waitConnected(timeout: .seconds(10)), let sessions = try? await gateway.activeSessions() else { return }
        AppLog.liveActivity.notice("active sessions: \(sessions.map(\.status).joined(separator: ","), privacy: .public)")
        for session in sessions where session.isAwaitingInput || Self.runningStatuses.contains(session.status) {
            guard tracker.turn(runtimeID: session.runtimeID) == nil else { continue }
            storedByRuntime[session.runtimeID] = session.storedID
            await prepareIdentity(session.storedID)
            let profile = ProfileScope.normalized(identity(session.storedID, nil).profile)
            guard let live = try? await gateway.resumeSession(storedID: session.storedID, profile: profile),
                  live.running || !live.openRequests.isEmpty, tracker.turn(runtimeID: live.runtimeID) == nil else { continue }
            storedByRuntime[live.runtimeID] = session.storedID
            handle(tracker.adopt(runtimeID: live.runtimeID, startedAt: live.turnStartedAt, now: now(), requests: live.openRequests))
        }
    }

    private static let runningStatuses: Set<String> = ["working", "streaming", "starting"]

    private func waitConnected(timeout: Duration) async -> Bool {
        let gateway = gateway
        let sleep = sleep
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await state in gateway.connectionStates() where state == .connected { return true }
                return false
            }
            group.addTask {
                try? await sleep(timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    // MARK: Answering from the Lock Screen

    /// An intent answered an approval: read the request back from the server, check it still may be answered here and
    /// answer it. Never answers a request the server no longer lists, nor one the policy keeps for the app.
    func answer(_ answer: ApprovalAnswer) async -> AnswerOutcome {
        guard answering.insert(answer.requestID).inserted else { return .alreadyAnswered }
        defer { answering.remove(answer.requestID) }
        await gateway.reconnectNow()
        guard await waitConnected(timeout: .seconds(15)) else { return fail(answer, "Couldn't reach Hermes. Open the app to answer.") }
        // An activity that was started before the agent was known carries no profile.
        if ProfileScope.normalized(answer.profile) == nil { await prepareIdentity(answer.storedSessionID) }
        let profile = ProfileScope.normalized(answer.profile) ?? identity(answer.storedSessionID, nil).profile
        let live: LiveSession
        do {
            live = try await gateway.resumeSession(storedID: answer.storedSessionID, profile: profile)
        } catch {
            return fail(answer, "Couldn't reach Hermes. Open the app to answer.")
        }
        storedByRuntime[live.runtimeID] = answer.storedSessionID
        handle(tracker.replaceRequests(runtimeID: live.runtimeID, with: live.openRequests))
        guard let request = live.openRequests.first(where: { $0.id == answer.requestID }), case let .approval(approval) = request else {
            publish(live.runtimeID, force: true)
            onAnswered?(answer.requestID, answer.storedSessionID)
            return .alreadyAnswered
        }
        let choice: ApprovalChoice = answer.choice == .once ? .once : .deny
        guard approval.choices.contains(choice) else { return needsApp(live.runtimeID) }
        if choice == .once, !LockScreenApprovalPolicy.verdict(for: approval).canAnswerHere { return needsApp(live.runtimeID) }
        do {
            try await gateway.answer(approval, choice: choice)
        } catch {
            return fail(answer, "Couldn't send the answer. Open the app.")
        }
        notices[live.runtimeID] = choice == .once ? "Allowed once · continuing" : "Denied · continuing"
        handle(tracker.resolve(requestID: approval.id))
        onAnswered?(approval.id, answer.storedSessionID)
        publish(live.runtimeID)
        beginBackgroundTaskIfNeeded()
        return .answered
    }

    private func needsApp(_ runtime: String) -> AnswerOutcome {
        notices[runtime] = "Open Hermes to answer."
        publish(runtime, force: true)
        return .needsApp
    }

    private func fail(_ answer: ApprovalAnswer, _ text: String) -> AnswerOutcome {
        if let runtime = activityByRuntime.keys.first(where: { lastShown[$0]?.request?.id == answer.requestID }) {
            notices[runtime] = text
            publish(runtime, force: true)
        }
        return .unavailable
    }

    // MARK: Content

    private func storedID(of runtime: String) -> String? {
        storedByRuntime[runtime] ?? storedIDLookup(runtime)
    }

    private func makeState(for turn: TurnTracker.Turn) -> TurnActivityAttributes.ContentState {
        let runtime = turn.runtimeID
        let stored = storedID(of: runtime)
        let who = identity(stored, titleByRuntime[runtime])
        var state = TurnActivityAttributes.ContentState(
            phase: .thinking, chatID: stored, profile: who.profile, chatTitle: who.title, agentName: who.agentName,
            avatarFile: who.avatarFile, step: "Thinking", symbol: "brain"
        )
        switch turn.step {
        case .thinking:
            break
        case let .tool(title, symbol):
            state.phase = .tool
            // "Show Tool Calls" off: the Lock Screen does not name the tool either.
            state.step = preferences.showToolActivity ? title : "Working"
            state.symbol = preferences.showToolActivity ? symbol : "gearshape"
        case .writing:
            state.phase = .writing
            state.step = "Writing the reply"
            state.symbol = "text.cursor"
        }
        switch turn.request {
        case let .approval(approval)?:
            state.phase = .approval
            state.step = "Needs your approval"
            state.symbol = "hand.raised.fill"
            state.request = .init(
                id: approval.id, runtimeID: runtime, storedSessionID: stored ?? "", profile: who.profile ?? "",
                text: approval.command, reason: approval.description.isEmpty ? nil : approval.description,
                canAnswerHere: stored != nil && LockScreenApprovalPolicy.verdict(for: approval).canAnswerHere
            )
        case let .clarify(clarify)?:
            state.phase = .clarify
            state.step = "Needs your input"
            state.symbol = "questionmark.bubble.fill"
            state.request = .init(
                id: clarify.id, runtimeID: runtime, storedSessionID: stored ?? "", profile: who.profile ?? "",
                text: clarify.questions.first?.question ?? "Hermes has a question for you.", reason: nil, canAnswerHere: false
            )
        case let other?:
            // A connection card, a masked input or another prompt: "Needs your input", worded without anything the user
            // would type (a password prompt never names its variable or site on the Lock Screen).
            state.phase = .clarify
            state.step = "Needs your input"
            state.symbol = "questionmark.bubble.fill"
            state.request = .init(
                id: other.id, runtimeID: runtime, storedSessionID: stored ?? "", profile: who.profile ?? "",
                text: PromptCopy.summary(of: other), reason: nil, canAnswerHere: false
            )
        case nil:
            break
        }
        state.notice = notices[runtime]
        return state
    }

    /// The user leaves while a turn runs: ActivityKit only starts activities for an app in front, so this is the last chance.
    private func startDueActivities() {
        for runtime in tracker.turns.keys where activityByRuntime[runtime] == nil {
            startTasks[runtime]?.cancel()
            startTasks[runtime] = Task { [weak self] in await self?.startActivity(runtime) }
        }
    }

    private func alert(for state: TurnActivityAttributes.ContentState) -> ActivityAlert? {
        switch state.phase {
        case .approval: ActivityAlert(title: "\(state.agentName) needs your approval", body: state.request?.text ?? state.chatTitle)
        case .clarify: ActivityAlert(title: "\(state.agentName) needs your input", body: state.request?.text ?? state.chatTitle)
        default: nil
        }
    }
}
