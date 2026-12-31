import Foundation
import HermesCore
import Observation

/// Tells the server's Live Activity plugin which activities may be pushed to, so a turn keeps updating on the Lock Screen
/// while the app is suspended (`fogrye/hermes-live-activity` (https://fj.kuvsh.pro/fogrye/hermes-live-activity), README "Live Activities").
///
/// **Who updates the activity.** While the app is open it does (local `Activity.update`, as before) and says so with a
/// *presence* lease that the server honours: it stays quiet for 45 s after each announcement, which this registry renews
/// every 20 s. The moment the app leaves it announces that, and the server pushes the state it knows at once; when the lease
/// lapses (the app was killed) the server takes over by itself. Coming back, `LiveActivityCoordinator.reconcile()` publishes
/// the truth locally, which supersedes whatever the server sent last.
///
/// **Without a plugin** (the status route answers 404) nothing here sends anything, nobody is told and the user sees no
/// error: the app behaves as it did before pushes existed.
@MainActor
@Observable
final class LiveActivityPushRegistry {
    /// What the server offers, for Settings and for the decision to register at all.
    private(set) var availability: LiveActivityPushAvailability

    @ObservationIgnored private let service: (any LiveActivityPushServicing)?
    @ObservationIgnored let deviceID: String
    @ObservationIgnored private let environment: PushEnvironment
    @ObservationIgnored private let bundleID: String
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let remember: (LiveActivityPushAvailability) -> Void

    /// What the app knows about each of its activities: identity for the server to build the content state on, and the token.
    private struct Entry {
        var sessionID = ""
        var profile = ""
        var base = LiveActivityRegistration.Identity(chatTitle: "", agentName: "")
        var showTools = true
        var token: String?
    }

    @ObservationIgnored private var entries: [String: Entry] = [:]
    /// What the server acknowledged (what is compared with `entries` to decide what to send).
    @ObservationIgnored private var confirmed: [String: LiveActivityRegistration] = [:]
    @ObservationIgnored private var pushToStart: String?
    @ObservationIgnored private var confirmedPushToStart: String?
    @ObservationIgnored private var wantsPushToStart = true
    @ObservationIgnored private var foreground: Bool
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var presenceTask: Task<Void, Never>?
    @ObservationIgnored private let presence: PresenceCalls
    @ObservationIgnored private var lastProbe: Date?
    @ObservationIgnored private var probing = false

    /// How often the foreground lease is renewed (the server's lease lasts 45 s).
    nonisolated static let renewal: Duration = .seconds(20)
    /// A failed registration is tried again after this long.
    nonisolated static let retryDelay: Duration = .seconds(15)
    /// The status route is asked again no sooner than this (a launch, a return to the app and a reconnect all ask).
    nonisolated static let probeInterval: TimeInterval = 60
    /// How long `clear()` waits for each of its steps that need the server: sign-out clears the Keychain only after it.
    nonisolated static let stopWait: Duration = .seconds(3)

    /// `service == nil`: this server is not a dashboard that can carry the plugin's routes; nothing is ever sent.
    init(
        service: (any LiveActivityPushServicing)? = nil,
        deviceID: String = UUID().uuidString,
        environment: PushEnvironment = .sandbox,
        bundleID: String = "xyz.kuvshynov.hermes",
        isForeground: Bool = true,
        cached: LiveActivityPushAvailability = .unknown,
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping @Sendable () -> Date = Date.init,
        remember: @escaping (LiveActivityPushAvailability) -> Void = { _ in }
    ) {
        self.service = service
        self.deviceID = deviceID
        self.environment = environment
        self.bundleID = bundleID
        self.sleep = sleep
        presence = PresenceCalls(sleep: sleep)
        self.now = now
        self.remember = remember
        foreground = isForeground
        availability = service == nil ? .unavailable : cached
    }

    /// The server pushes to this activity: the app need not mark it "Updates paused" when its own background time runs out.
    func covers(activityID: String) -> Bool {
        availability.isReady && confirmed[activityID] != nil
    }

    // MARK: Feature detection

    /// Asks the server whether its plugin is there and ready. Failures to reach it change nothing.
    func probe(force: Bool = false) async {
        guard service != nil, !probing else { return }
        if !force, let lastProbe, now().timeIntervalSince(lastProbe) < Self.probeInterval, availability != .unknown { return }
        probing = true
        defer { probing = false }
        await probeNow()
        sync()
    }

    private func probeNow() async {
        guard let service else { return }
        do {
            let found = try await service.liveActivityPushAvailability()
            lastProbe = now()
            guard found != availability else { return }
            availability = found
            remember(found)
            AppLog.liveActivity.notice("background updates: \(String(describing: found), privacy: .public)")
        } catch {
            AppLog.liveActivity.notice("the Live Activity plugin could not be asked: \(String(describing: error), privacy: .private)")
        }
    }

    // MARK: Activities

    /// An activity started (or was adopted, or its identity changed): the server needs its chat, agent and avatar.
    func activity(id: String, state: TurnActivityAttributes.ContentState, showTools: Bool) {
        guard service != nil else { return }
        var entry = entries[id] ?? Entry()
        entry.sessionID = state.chatID ?? ""
        entry.profile = state.profile ?? ""
        entry.base = .init(
            chatTitle: state.chatTitle, agentName: state.agentName, avatarFile: state.avatarFile,
            chatID: state.chatID, profile: state.profile
        )
        entry.showTools = showTools
        let unchanged = entries[id].map {
            $0.sessionID == entry.sessionID && $0.profile == entry.profile && $0.base == entry.base && $0.showTools == entry.showTools
        } ?? false
        guard !unchanged else { return }
        entries[id] = entry
        sync()
    }

    /// The activity's push token (the current one first, then each rotation).
    func token(_ data: Data, for id: String) {
        guard service != nil else { return }
        let hex = data.map { String(format: "%02x", $0) }.joined()
        var entry = entries[id] ?? Entry()
        guard entry.token != hex else { return }
        entry.token = hex
        entries[id] = entry
        sync()
    }

    /// The activity ended here: the server forgets it (it ends its own copy of the turn too, which is harmless).
    func ended(id: String) {
        guard entries.removeValue(forKey: id) != nil || confirmed[id] != nil else { return }
        sync()
    }

    /// The server's push ended the activity: it is forgotten here without telling the server. A removal from the app would
    /// release the server's claim on the finish alert, and its notification would follow the alert the activity gave.
    func finishedByServer(id: String) {
        entries[id] = nil
        confirmed[id] = nil
    }

    /// Sign-out or the switch turned off: every registration goes, and the push-to-start token with it.
    func clear() async {
        entries = [:]
        wantsPushToStart = false
        presenceTask?.cancel()
        presenceTask = nil
        retryTask?.cancel()
        retryTask = nil
        // Bounded: a server that hangs does not hold up sign-out. The removals are still asked for.
        if let syncing = syncTask { await syncing.wait(upTo: Self.stopWait, sleep: sleep) }
        await Task { await syncOnce() }.wait(upTo: Self.stopWait, sleep: sleep)
    }

    // MARK: Push to start

    func pushToStartToken(_ data: Data) {
        guard service != nil else { return }
        pushToStart = data.map { String(format: "%02x", $0) }.joined()
        sync()
    }

    /// Live Activities are switched off in Settings: the server must not open one either.
    func setPushToStartWanted(_ wanted: Bool) {
        guard wantsPushToStart != wanted else { return }
        wantsPushToStart = wanted
        sync()
    }

    // MARK: Presence

    /// The app came to the front (a lease, renewed while it stays there) or went away (the server takes over at once).
    func setForeground(_ value: Bool) {
        foreground = value
        guard service != nil else { return }
        presenceTask?.cancel()
        presenceTask = nil
        if value {
            startRenewingIfNeeded()
        } else {
            presenceTask = Task { [weak self] in
                // `announceLeaving` took over before this ran.
                guard !Task.isCancelled else { return }
                await self?.sendPresence(foreground: false)
            }
        }
    }

    /// Resolves once the "left" announcement went out (the caller holds a background task meanwhile).
    func announceLeaving() async {
        foreground = false
        presenceTask?.cancel()
        presenceTask = nil
        await sendPresence(foreground: false)
    }

    private var hasSomethingToProtect: Bool {
        !entries.isEmpty || (wantsPushToStart && confirmedPushToStart != nil)
    }

    private func startRenewingIfNeeded() {
        guard presenceTask == nil, foreground, availability.isReady, hasSomethingToProtect else { return }
        presenceTask = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let self, foreground, hasSomethingToProtect else { break }
                await sendPresence(foreground: true)
                do { try await sleep(Self.renewal) } catch { break }
            }
            self?.presenceTask = nil
        }
    }

    private func sendPresence(foreground value: Bool) async {
        guard let service, availability.isReady else { return }
        let id = deviceID
        await presence.send(foreground: value, isForeground: { self.foreground }, request: {
            do {
                try await service.liveActivityPresence(deviceID: id, foreground: value, activityIDs: [])
            } catch {
                AppLog.liveActivity.notice("presence not sent: \(String(describing: error), privacy: .private)")
            }
        })
    }

    // MARK: Syncing

    /// Brings the server in line with what the app knows. One run at a time; a change that arrives meanwhile runs it again.
    private func sync() {
        guard service != nil else { return }
        if syncTask != nil {
            syncAgain = true
            return
        }
        syncTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                syncAgain = false
                await syncOnce()
            } while syncAgain && !Task.isCancelled
            syncTask = nil
        }
    }

    private func syncOnce() async {
        guard let service else { return }
        if availability == .unknown { await probeNow() }
        guard availability.isReady else { return }
        var desired: [String: LiveActivityRegistration] = [:]
        for (id, entry) in entries {
            guard let token = entry.token, !entry.sessionID.isEmpty else { continue }
            desired[id] = LiveActivityRegistration(
                activityID: id, deviceID: deviceID, sessionID: entry.sessionID, profile: entry.profile, pushToken: token,
                environment: environment, bundleID: bundleID, showTools: entry.showTools, base: entry.base
            )
        }
        var failed = false
        // The lease first: a registration that reached the server before the app said it is open would be "caught up" by
        // a push while the app updates the same activity itself.
        if foreground, !desired.isEmpty, desired.contains(where: { confirmed[$0.key] != $0.value }) {
            await sendPresence(foreground: true)
        }
        for (id, registration) in desired.sorted(by: { $0.key < $1.key }) where confirmed[id] != registration {
            do {
                try await service.registerLiveActivity(registration)
                confirmed[id] = registration
                AppLog.liveActivity.notice("registered \(id, privacy: .public) for pushes")
            } catch {
                failed = true
                AppLog.liveActivity.error("registering \(id, privacy: .public) failed: \(String(describing: error), privacy: .private)")
            }
        }
        for id in confirmed.keys.sorted() where desired[id] == nil && entries[id]?.token == nil {
            do {
                try await service.unregisterLiveActivity(id: id)
                confirmed[id] = nil
            } catch {
                failed = true
            }
        }
        let token = wantsPushToStart && availability == .ready(pushToStart: true) ? pushToStart : nil
        if token != confirmedPushToStart {
            do {
                if let token {
                    try await service.registerPushToStart(deviceID: deviceID, token: token, environment: environment, bundleID: bundleID)
                } else {
                    try await service.unregisterPushToStart(deviceID: deviceID)
                }
                confirmedPushToStart = token
            } catch {
                failed = true
            }
        }
        if failed { scheduleRetry() } else { startRenewingIfNeeded() }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self, sleep] in
            do { try await sleep(Self.retryDelay) } catch { return }
            guard let self else { return }
            retryTask = nil
            sync()
        }
    }
}

extension LiveActivityPushAvailability {
    /// How Settings words it.
    var settingsText: String {
        switch self {
        case .unknown: "Checking…"
        case .unavailable: "Not available on this server"
        case .notReady: "Not set up on this server"
        case .ready: "On (server)"
        }
    }

    /// What is kept between launches so Settings draws the right words on its first frame.
    var cacheValue: String {
        switch self {
        case .unknown: "unknown"
        case .unavailable: "unavailable"
        case .notReady: "notReady"
        case .ready(let pushToStart): pushToStart ? "ready+start" : "ready"
        }
    }

    init(cacheValue: String?) {
        switch cacheValue {
        case "unavailable": self = .unavailable
        case "notReady": self = .notReady(problems: [])
        case "ready": self = .ready(pushToStart: false)
        case "ready+start": self = .ready(pushToStart: true)
        default: self = .unknown
        }
    }
}
