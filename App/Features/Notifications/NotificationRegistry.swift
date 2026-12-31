import Foundation
import HermesCore
import Observation

/// What the app owes the server's plugin for regular notifications (`fogrye/hermes-live-activity` (https://fj.kuvsh.pro/fogrye/hermes-live-activity), README
/// "Notifications"): this device's APNs token with its four switches while notifications are allowed and wanted, and a
/// foreground lease naming the chats in front of the user so that none is sent for them.
///
/// **When the device is registered.** All of these hold: the server's status route says the plugin sends notifications
/// (a 404 or an older plugin: "not available on this server", nothing is ever sent), iOS allows notifications, the system
/// gave this install a token and at least one switch is on. A change in any of them registers again or removes the
/// registration (sign-out, a server switch, switching everything off, revoking the permission in iOS Settings).
///
/// **When permission is asked.** Never at launch: the first time a turn runs on a server that can send notifications, or
/// from the Settings row.
@MainActor
@Observable
final class NotificationRegistry {
    /// What the server offers, for Settings and for the decision to register at all.
    private(set) var availability: NotificationAvailability
    private(set) var permission: NotificationPermission
    /// A token is known and the server has this device registered with it.
    private(set) var isRegistered = false

    @ObservationIgnored private let service: (any NotificationPushServicing)?
    @ObservationIgnored private let center: any NotificationCentering
    @ObservationIgnored let deviceID: String
    @ObservationIgnored private let environment: PushEnvironment
    @ObservationIgnored private let bundleID: String
    @ObservationIgnored private let serverID: String
    @ObservationIgnored private let preferences: () -> NotificationEventPreferences
    @ObservationIgnored private let tracker: OpenChatTracker
    /// The device was registered (or registered again after being unregistered): the chats it started are reported anew.
    @ObservationIgnored var onRegistered: (@MainActor () -> Void)?
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let remember: (NotificationAvailability, NotificationPermission) -> Void
    @ObservationIgnored private var hasAsked: Bool
    @ObservationIgnored private let markAsked: () -> Void
    @ObservationIgnored private var token: String?
    /// What the server acknowledged; `nil` after a removal or before anything was sent.
    @ObservationIgnored private var confirmed: NotificationRegistration?
    /// The server was told there is no registration (so a removal is not sent again and again).
    @ObservationIgnored private var confirmedAbsent = false
    @ObservationIgnored private var foreground: Bool
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var presenceTask: Task<Void, Never>?
    /// Ends when every presence call made so far has been answered.
    @ObservationIgnored private var presenceSent: Task<Void, Never>?
    /// The registration is being removed: no presence call may start.
    @ObservationIgnored private var isRemoving = false
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var lastProbe: Date?
    @ObservationIgnored private var probing = false
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var isStopped = false

    /// How often the foreground lease is renewed (the server's lease lasts 45 s).
    nonisolated static let renewal: Duration = .seconds(20)
    /// A failed registration is tried again after this long.
    nonisolated static let retryDelay: Duration = .seconds(15)
    /// The status route is asked again no sooner than this.
    nonisolated static let probeInterval: TimeInterval = 60
    /// How long "left" and a removal wait for a cancelled presence call to end before they go out anyway.
    nonisolated static let presenceWait: Duration = .seconds(1)
    /// How long sign-out waits for each of its steps that need the server: the Keychain is cleared, and the next sign-in
    /// starts, only after it.
    nonisolated static let stopWait: Duration = .seconds(3)

    /// `service == nil`: this server is not a dashboard that can carry the plugin's routes; nothing is ever sent.
    init(
        service: (any NotificationPushServicing)? = nil,
        center: any NotificationCentering,
        tracker: OpenChatTracker,
        deviceID: String = UUID().uuidString,
        environment: PushEnvironment = .sandbox,
        bundleID: String = "xyz.kuvshynov.hermes",
        serverID: String,
        preferences: @escaping () -> NotificationEventPreferences = { .init() },
        isForeground: Bool = true,
        cachedAvailability: NotificationAvailability = .unknown,
        cachedPermission: NotificationPermission = .notDetermined,
        hasAsked: Bool = false,
        markAsked: @escaping () -> Void = {},
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping @Sendable () -> Date = Date.init,
        remember: @escaping (NotificationAvailability, NotificationPermission) -> Void = { _, _ in }
    ) {
        self.service = service
        self.center = center
        self.tracker = tracker
        self.deviceID = deviceID
        self.environment = environment
        self.bundleID = bundleID
        self.serverID = serverID
        self.preferences = preferences
        self.sleep = sleep
        self.now = now
        self.remember = remember
        self.hasAsked = hasAsked
        self.markAsked = markAsked
        foreground = isForeground
        availability = service == nil ? .unavailable : cachedAvailability
        permission = cachedPermission
    }

    // MARK: Lifecycle

    /// Reads the permission, asks the server what it offers and registers. `turns` is the gateway's event stream: the first
    /// turn that runs is the moment to ask for permission.
    func start(token: String?, turns: AsyncStream<GatewayEvent>? = nil) {
        self.token = token
        tracker.onChange = { [weak self] in self?.openChatsChanged() }
        tracker.onShown = { [weak self] id in
            // Only while the user is looking: a new chat learns its id when its first message goes out, which can be just after
            // the user left, and the alert for what the chat is waiting on must stay.
            guard let self, foreground else { return }
            Task { await center.removeDelivered(threadID: id) }
        }
        if let turns {
            turnTask = Task { [weak self] in
                for await event in turns {
                    guard let self else { return }
                    if case .messageStart = event.kind { await turnStarted() }
                }
            }
        }
        Task { await refresh() }
    }

    /// The system gave this install a token (or a new one).
    func tokenReceived(_ hex: String) {
        guard token != hex else { return }
        token = hex
        sync()
    }

    /// Sign-out, an expired session or a server switch: the registration goes, so the old server sends nothing to this device,
    /// and what the notification center still shows from it goes too.
    func stop() async {
        isStopped = true
        turnTask?.cancel()
        turnTask = nil
        presenceTask?.cancel()
        presenceTask = nil
        retryTask?.cancel()
        retryTask = nil
        tracker.onChange = nil
        tracker.onShown = nil
        onRegistered = nil
        // What is still on its way must end first, or it reaches the server after the removal.
        let syncing = syncTask
        let sending = presenceSent
        syncing?.cancel()
        sending?.cancel()
        await wait(for: Task {
            await syncing?.value
            await sending?.value
        }, upTo: Self.stopWait)
        if let service, availability.isReady || confirmed != nil {
            let id = deviceID
            await wait(for: Task {
                do { try await service.unregisterNotifications(deviceID: id) } catch {
                    AppLog.notifications.notice("the registration could not be removed: \(String(describing: error), privacy: .private)")
                }
            }, upTo: Self.stopWait)
        }
        confirmed = nil
        isRegistered = false
        center.removeAllDelivered()
        center.setBadge(0)
    }

    // MARK: Permission and feature detection

    /// The permission and the server's answer, read again (a launch, a return to the app, Settings opening).
    func refresh(force: Bool = false) async {
        let current = await center.permission()
        if current != permission {
            permission = current
            remember(availability, permission)
        }
        if current == .allowed { center.registerForRemoteNotifications() }
        await probe(force: force)
        sync()
    }

    /// Asks the server whether its plugin sends notifications. Failures to reach it change nothing.
    func probe(force: Bool = false) async {
        guard service != nil, !probing, !isStopped else { return }
        if !force, let lastProbe, now().timeIntervalSince(lastProbe) < Self.probeInterval, availability != .unknown { return }
        probing = true
        defer { probing = false }
        await probeNow()
    }

    private func probeNow() async {
        guard let service else { return }
        do {
            let found = try await service.notificationAvailability()
            lastProbe = now()
            guard found != availability else { return }
            availability = found
            remember(availability, permission)
            AppLog.notifications.notice("notifications: \(String(describing: found), privacy: .public)")
        } catch {
            AppLog.notifications.notice("the notification plugin could not be asked: \(String(describing: error), privacy: .private)")
        }
    }

    /// Shows the system prompt when it has not been shown (the Settings row, or the first running turn). Does nothing for a
    /// server that cannot send notifications: the prompt would buy nothing.
    func requestPermission() async {
        guard permission == .notDetermined else { return }
        hasAsked = true
        markAsked()
        _ = await center.requestPermission()
        await refresh(force: true)
    }

    /// A turn runs: the first one on a server that can send notifications asks for permission.
    func turnStarted() async {
        guard permission == .notDetermined, !hasAsked, !isStopped else { return }
        await probe()
        guard availability.isReady else { return }
        await requestPermission()
    }

    // MARK: Preferences and registration

    func preferencesChanged() { sync() }

    /// The server says it can send and the device is allowed: what is wanted on the server, `nil` for nothing.
    private var desired: NotificationRegistration? {
        let prefs = preferences()
        guard service != nil, availability.isReady, permission == .allowed, let token, !prefs.isAllOff else { return nil }
        return NotificationRegistration(
            token: token, environment: environment, bundleID: bundleID, profiles: [], prefs: prefs, server: serverID
        )
    }

    private func sync() {
        guard service != nil, !isStopped else { return }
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
        guard let service, availability.isReady, !isStopped else { return }
        let wanted = desired
        guard wanted != confirmed || (wanted == nil && !confirmedAbsent) else {
            startRenewingIfNeeded()
            return
        }
        do {
            if let wanted {
                let wasRegistered = confirmed != nil
                try await service.registerNotifications(deviceID: deviceID, wanted)
                confirmed = wanted
                confirmedAbsent = false
                AppLog.notifications.notice("registered for notifications")
                // A registration made anew (a launch, a new token, a server that lost it): the server hears again which chats are ours.
                if !wasRegistered { onRegistered?() }
            } else {
                isRemoving = true
                defer { isRemoving = false }
                presenceTask?.cancel()
                presenceTask = nil
                if let sending = presenceSent { await cancel(sending) }
                try await service.unregisterNotifications(deviceID: deviceID)
                confirmed = nil
                confirmedAbsent = true
            }
            isRegistered = confirmed != nil
            startRenewingIfNeeded()
        } catch {
            AppLog.notifications.error("the notification registration failed: \(String(describing: error), privacy: .private)")
            // A removal that failed left the registration in place: its lease is renewed until the retry.
            startRenewingIfNeeded()
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil, !isStopped else { return }
        retryTask = Task { [weak self, sleep] in
            do { try await sleep(Self.retryDelay) } catch { return }
            guard let self else { return }
            retryTask = nil
            sync()
        }
    }

    // MARK: Presence

    /// The app came to the front (a lease, renewed while it stays there) or went away.
    func setForeground(_ value: Bool) {
        foreground = value
        presenceTask?.cancel()
        presenceTask = nil
        guard service != nil, confirmed != nil else { return }
        if value {
            startRenewingIfNeeded()
        } else {
            presenceTask = Task { [weak self] in await self?.sendPresence(foreground: false) }
        }
    }

    /// Resolves once the "left" announcement went out (the caller holds a background task meanwhile).
    func announceLeaving() async {
        foreground = false
        presenceTask?.cancel()
        presenceTask = nil
        guard confirmed != nil else { return }
        await sendPresence(foreground: false)
    }

    private func openChatsChanged() {
        guard foreground, confirmed != nil, !isStopped else { return }
        Task { [weak self] in await self?.sendPresence(foreground: true) }
    }

    private func startRenewingIfNeeded() {
        guard presenceTask == nil, foreground, confirmed != nil, !isStopped else { return }
        presenceTask = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let self, foreground, confirmed != nil else { break }
                await sendPresence(foreground: true)
                do { try await sleep(Self.renewal) } catch { break }
            }
            self?.presenceTask = nil
        }
    }

    /// Removes what the notification center still shows for a chat (it was answered or opened).
    func removeDeliveredNotifications(threadID: String) async {
        await center.removeDelivered(threadID: threadID)
    }

    /// The app goes to the background: an approval or question that arrived for the chat in front (and was not shown) and
    /// is still waiting is posted again, so leaving a moment after it was sent loses nothing.
    func repostWaiting(_ held: [NotificationRouter.Held], isWaiting: (String) -> Bool) {
        for item in held where isWaiting(item.session) {
            AppLog.notifications.notice("a request that arrived while its chat was in front still waits: posted again")
            center.repost(item.content, identifier: item.identifier)
        }
    }

    private func sendPresence(foreground value: Bool) async {
        // Checked here, not where the call was asked for: a `Task` made before a removal runs after it.
        guard let service, availability.isReady, confirmed != nil, !isStopped, !isRemoving else { return }
        let id = deviceID
        let open = value ? tracker.openIDs : []
        let earlier = presenceSent
        // One after the other, so that the server gets them in order. "Left" does not let an earlier call hold it up: that
        // call is cancelled and waited for only briefly, or a slow "foreground" would have the server keep quiet for a lease.
        let call = Task {
            if let earlier {
                if value {
                    await withTaskCancellationHandler { await earlier.value } onCancel: { earlier.cancel() }
                } else {
                    await cancel(earlier)
                }
            }
            // A "foreground" that waited while the app left is no longer true.
            guard !Task.isCancelled, !value || foreground else { return }
            do {
                try await service.notificationPresence(deviceID: id, foreground: value, openSessions: open)
            } catch {
                AppLog.notifications.notice("presence not sent: \(String(describing: error), privacy: .private)")
            }
        }
        presenceSent = call
        await call.value
    }

    /// Cancels a presence call, its request included, and waits briefly for it to end.
    private func cancel(_ call: Task<Void, Never>) async {
        call.cancel()
        await wait(for: call, upTo: Self.presenceWait)
    }

    /// Returns when `task` ended or `limit` passed, whichever is first; the task goes on. (A task group would wait for a
    /// request that does not heed its cancellation.)
    private func wait(for task: Task<Void, Never>, upTo limit: Duration) async {
        let (ended, signal) = AsyncStream.makeStream(of: Void.self)
        Task {
            await task.value
            signal.finish()
        }
        let timer = Task { [sleep] in
            try? await sleep(limit)
            signal.finish()
        }
        for await _ in ended {}
        timer.cancel()
    }

    // MARK: Badge and local notices

    /// The app icon's badge: the chats that wait for an answer (the server's push sets it too, as the number of open requests).
    func setBadge(_ count: Int) {
        center.setBadge(count)
    }

    /// An answer given from a notification could not be given there: the notification says so and a tap opens the chat.
    func postNeedsApp(for payload: NotificationPayload, text: String) {
        var info: [String: Any] = [:]
        var body: [String: Any] = ["event": NotificationPayload.Event.needsInput.rawValue]
        if let session = payload.session { body["session"] = session }
        if let profile = payload.profile { body["profile"] = profile }
        if let server = payload.server { body["server"] = server }
        if let url = payload.url { body["url"] = url.absoluteString }
        info["hermes"] = body
        center.postLocal(title: "Open Hermes to answer", body: text, userInfo: info, threadID: payload.threadID)
    }
}

extension NotificationAvailability {
    /// How Settings words it, with the permission it stands next to.
    func settingsText(permission: NotificationPermission) -> String {
        switch self {
        case .unknown: "Checking…"
        case .unavailable: "Not available on this server"
        case .notReady: "Not set up on this server"
        case .ready:
            switch permission {
            case .notDetermined: "Not turned on yet"
            case .denied: "Off in the iOS Settings app"
            case .allowed: "On"
            }
        }
    }
}
