import Foundation
import HermesCore
import Synchronization
import Testing
import UserNotifications
@testable import Hermes

@MainActor
final class FakeNotificationCenter: NotificationCentering {
    var current: NotificationPermission
    /// What the system prompt answers; granting moves the permission to allowed.
    var grants = true
    private(set) var promptCount = 0
    private(set) var remoteRegistrations = 0
    private(set) var removedThreads: [String] = []
    private(set) var removedAll = 0
    private(set) var badges: [Int] = []
    private(set) var local: [(title: String, body: String, thread: String?, url: String?)] = []
    private(set) var reposted: [String] = []

    init(permission: NotificationPermission = .allowed) { current = permission }

    func permission() async -> NotificationPermission { current }

    func requestPermission() async -> Bool {
        promptCount += 1
        current = grants ? .allowed : .denied
        return grants
    }

    func registerForRemoteNotifications() { remoteRegistrations += 1 }
    func removeDelivered(threadID: String) async { removedThreads.append(threadID) }
    func removeAllDelivered() { removedAll += 1 }
    func setBadge(_ count: Int) { badges.append(count) }

    func postLocal(title: String, body: String, userInfo: [String: Any], threadID: String?) {
        let url = (userInfo["hermes"] as? [String: Any])?["url"] as? String
        local.append((title, body, threadID, url))
    }

    func repost(_ content: UNNotificationContent, identifier: String) {
        reposted.append(identifier)
    }
}

final class FakeNotificationService: NotificationPushServicing {
    struct State {
        var availability: NotificationAvailability = .ready
        var calls: [String] = []
        var registrations: [NotificationRegistration] = []
        var presences: [(foreground: Bool, open: [String])] = []
        var failRegistrations = 0
        var probeError = false
        var reports: [[String]] = []
        /// The `sent` list of every report the server took.
        var sends: [[String]] = []
        var failReports = 0
        var acceptsReports = true
        /// The next chat report waits for `releaseReport()` before it reaches the server.
        var holdNextReport = false
        /// The next presence call waits for `releasePresence()` before it reaches the server.
        var holdNextPresence = false
        /// The next removal waits for `releaseRemoval()` before it reaches the server.
        var holdNextRemoval = false
        var cancelledPresences = 0
    }

    let state = Mutex(State())
    private let heldReport = Mutex<CheckedContinuation<Void, Never>?>(nil)
    var isHoldingReport: Bool { heldReport.withLock { $0 != nil } }
    func releaseReport() {
        heldReport.withLock {
            $0?.resume()
            $0 = nil
        }
    }
    var calls: [String] { state.withLock { $0.calls } }
    private let heldPresence = Mutex<CheckedContinuation<Void, Never>?>(nil)
    /// The held presence calls whose request the app had cancelled by the time they were released.
    var cancelledPresences: Int { state.withLock { $0.cancelledPresences } }
    var isHoldingPresence: Bool { heldPresence.withLock { $0 != nil } }
    func releasePresence() {
        heldPresence.withLock {
            $0?.resume()
            $0 = nil
        }
    }
    private let heldRemoval = Mutex<CheckedContinuation<Void, Never>?>(nil)
    var isHoldingRemoval: Bool { heldRemoval.withLock { $0 != nil } }
    func releaseRemoval() {
        heldRemoval.withLock {
            $0?.resume()
            $0 = nil
        }
    }
    var registrations: [NotificationRegistration] { state.withLock { $0.registrations } }
    var reports: [[String]] { state.withLock { $0.reports } }
    var sends: [[String]] { state.withLock { $0.sends } }
    var presences: [(foreground: Bool, open: [String])] { state.withLock { $0.presences } }
    func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }

    func notificationAvailability() async throws -> NotificationAvailability {
        try state.withLock { state in
            state.calls.append("status")
            if state.probeError { throw URLError(.notConnectedToInternet) }
            return state.availability
        }
    }

    func registerNotifications(deviceID: String, _ registration: NotificationRegistration) async throws {
        try state.withLock { state in
            state.calls.append("register")
            if state.failRegistrations > 0 {
                state.failRegistrations -= 1
                throw URLError(.timedOut)
            }
            state.registrations.append(registration)
        }
    }

    func unregisterNotifications(deviceID: String) async throws {
        let hold = state.withLock { state in
            defer { state.holdNextRemoval = false }
            return state.holdNextRemoval
        }
        if hold { await withCheckedContinuation { continuation in heldRemoval.withLock { $0 = continuation } } }
        state.withLock { $0.calls.append("unregister") }
    }

    func notificationPresence(deviceID: String, foreground: Bool, openSessions: [String]) async throws {
        let hold = state.withLock { state in
            defer { state.holdNextPresence = false }
            return state.holdNextPresence
        }
        if hold {
            await withCheckedContinuation { continuation in heldPresence.withLock { $0 = continuation } }
            if Task.isCancelled { state.withLock { $0.cancelledPresences += 1 } }
        }
        state.withLock {
            $0.calls.append("presence")
            $0.presences.append((foreground, openSessions))
        }
    }

    func reportOwnSessions(deviceID: String, sessionIDs: [String], sent: [String]) async throws -> Bool {
        let hold = state.withLock { state in
            defer { state.holdNextReport = false }
            return state.holdNextReport
        }
        if hold { await withCheckedContinuation { continuation in heldReport.withLock { $0 = continuation } } }
        return try state.withLock { state in
            state.calls.append("own-sessions")
            if state.failReports > 0 {
                state.failReports -= 1
                throw URLError(.timedOut)
            }
            guard state.acceptsReports else { return false }
            state.reports.append(sessionIDs)
            state.sends.append(sent)
            return true
        }
    }
}

@Suite("Notification registry")
@MainActor
struct NotificationRegistryTests {
    private final class Screen {
        var id: String?
        init(_ id: String?) { self.id = id }
    }

    private struct Rig {
        var registry: NotificationRegistry
        var service: FakeNotificationService
        var center: FakeNotificationCenter
        var tracker: OpenChatTracker
        var preferences: Preferences
        var asked: Box
        /// Set: the bounded waits for the server (`presenceWait`, `stopWait`) have run out.
        var timeUp: Flag
    }

    private final class Box { var asked = false }

    private final class Flag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    /// Nothing sleeps for real: the 15 s retry returns at once, the 20 s lease renewal waits for its task to be cancelled, and
    /// the bounded waits for the server run out when the test says so.
    private func make(
        permission: NotificationPermission = .allowed,
        availability: NotificationAvailability = .ready,
        token: String? = "ab12",
        hasAsked: Bool = false,
        noService: Bool = false,
        isForeground: Bool = true
    ) -> Rig {
        let service = FakeNotificationService()
        service.update { $0.availability = availability }
        let center = FakeNotificationCenter(permission: permission)
        let tracker = OpenChatTracker()
        let preferences = Preferences(defaults: TestDefaults.make())
        let box = Box()
        let timeUp = Flag()
        let registry = NotificationRegistry(
            service: noService ? nil : service, center: center, tracker: tracker, deviceID: "D1", environment: .sandbox,
            bundleID: "xyz.kuvshynov.hermes", serverID: "srv-1", preferences: { [preferences] in preferences.notificationEvents },
            isForeground: isForeground, hasAsked: hasAsked, markAsked: { box.asked = true },
            sleep: { duration in
                if duration == NotificationRegistry.retryDelay { return }
                if duration == PresenceCalls.cancelWait || duration == NotificationRegistry.stopWait {
                    while !timeUp.isSet { try await Task.sleep(for: .milliseconds(10)) }
                    return
                }
                try await Task.sleep(for: .seconds(3600))
            }
        )
        if let token { registry.start(token: token) } else { registry.start(token: nil) }
        return Rig(
            registry: registry, service: service, center: center, tracker: tracker, preferences: preferences, asked: box,
            timeUp: timeUp
        )
    }

    @Test func registersTheDeviceWithItsTokenAndSwitches() async {
        let rig = make()
        #expect(await eventually { !rig.service.registrations.isEmpty })
        let registration = rig.service.registrations.last
        #expect(registration?.token == "ab12" && registration?.environment == .sandbox && registration?.bundleID == "xyz.kuvshynov.hermes")
        #expect(registration?.server == "srv-1" && registration?.profiles.isEmpty == true)
        #expect(registration?.prefs == NotificationEventPreferences())
        #expect(rig.center.remoteRegistrations >= 1, "iOS is asked for a token once notifications are allowed")
        await rig.registry.stop()
    }

    /// Who alerts for an approval: the server's notification once this phone is registered, else the app may.
    @Test func theServerAlertsOnlyARegisteredPhone() async {
        let registered = make()
        #expect(await eventually { registered.registry.isRegistered })
        #expect(registered.registry.serverAlerts)
        await registered.registry.stop()

        for rig in [make(availability: .unavailable), make(permission: .denied)] {
            try? await Task.sleep(for: .milliseconds(100))
            #expect(!rig.registry.serverAlerts)
            await rig.registry.stop()
        }
    }

    @Test func theOwnChatsAreToldAgainWhenTheRegistrationIsMadeAnewButNotWhenOnlyTheTokenRotates() async {
        let rig = make()
        var announced = 0
        rig.registry.onRegistered = { announced += 1 }
        #expect(await eventually { announced == 1 })
        rig.registry.tokenReceived("cd34")
        #expect(await eventually { rig.service.registrations.last?.token == "cd34" })
        #expect(announced == 1, "a refreshed registration keeps what the server knows")
        rig.preferences.notifyNeedsInput = false
        rig.preferences.notifyFinished = false
        rig.preferences.notifyOtherClient = false
        rig.preferences.notifySchedule = false
        rig.registry.preferencesChanged()
        #expect(await eventually { rig.service.calls.last == "unregister" })
        rig.preferences.notifySchedule = true
        rig.registry.preferencesChanged()
        #expect(await eventually { announced == 2 })
        await rig.registry.stop()
    }

    @Test func leavingPostsAgainWhatSwallowedRequestsStillWait() {
        let rig = make()
        let content = UNMutableNotificationContent()
        let now = Date()
        let held = [
            NotificationRouter.Held(identifier: "waits", session: "s1", content: content, at: now),
            NotificationRouter.Held(identifier: "answered", session: "s2", content: content, at: now),
        ]
        rig.registry.repostWaiting(held, isWaiting: { $0 == "s1" })
        #expect(rig.center.reposted == ["waits"])
    }

    @Test func aServerWithoutThePluginIsNeverSentAnything() async {
        let rig = make(availability: .unavailable)
        await rig.registry.refresh(force: true)
        #expect(rig.registry.availability == .unavailable)
        #expect(!rig.service.calls.contains("register") && !rig.service.calls.contains("unregister"))
        await rig.registry.stop()
        #expect(!rig.service.calls.contains("unregister"), "nothing was registered, so nothing is removed")
    }

    @Test func aDashboardThatCannotCarryThePluginNeverTalksToTheNetwork() async {
        let rig = make(noService: true)
        await rig.registry.refresh(force: true)
        #expect(rig.registry.availability == .unavailable && rig.service.calls.isEmpty)
        await rig.registry.stop()
    }

    @Test func aPluginThatIsNotSetUpIsNotRegisteredWith() async {
        let rig = make(availability: .notReady(problems: ["not configured: key_id"]))
        await rig.registry.refresh(force: true)
        #expect(rig.registry.availability == .notReady(problems: ["not configured: key_id"]) && !rig.service.calls.contains("register"))
        await rig.registry.stop()
    }

    @Test func withoutPermissionTheServerIsToldThereIsNothing() async {
        let rig = make(permission: .denied)
        #expect(await eventually { rig.service.calls.contains("unregister") })
        #expect(!rig.service.calls.contains("register"))
        #expect(rig.center.remoteRegistrations == 0, "no token is asked for without permission")
        await rig.registry.stop()
    }

    @Test func nothingIsRegisteredBeforeTheSystemGaveATokenAndItIsAsSoonAsItDoes() async {
        let rig = make(token: nil)
        await rig.registry.refresh(force: true)
        #expect(!rig.service.calls.contains("register"))
        rig.registry.tokenReceived("cd34")
        #expect(await eventually { rig.service.registrations.last?.token == "cd34" })
        rig.registry.tokenReceived("ef56")
        #expect(await eventually { rig.service.registrations.last?.token == "ef56" }, "a rotated token replaces the old one")
        await rig.registry.stop()
    }

    @Test func aSwitchChangeIsSentOnceAndAnUnchangedStateIsNotSentAgain() async {
        let rig = make()
        #expect(await eventually { rig.service.registrations.count == 1 })
        rig.registry.preferencesChanged()
        await rig.registry.refresh(force: true)
        #expect(rig.service.registrations.count == 1)
        rig.preferences.notifyOtherClient = false
        rig.registry.preferencesChanged()
        #expect(await eventually { rig.service.registrations.count == 2 })
        #expect(rig.service.registrations.last?.prefs == .init(needsInput: true, finished: true, otherClient: false, schedule: true))
        await rig.registry.stop()
    }

    @Test func switchingEverythingOffRemovesTheRegistration() async {
        let rig = make()
        #expect(await eventually { rig.service.registrations.count == 1 })
        rig.preferences.notifyNeedsInput = false
        rig.preferences.notifyFinished = false
        rig.preferences.notifyOtherClient = false
        rig.preferences.notifySchedule = false
        rig.registry.preferencesChanged()
        #expect(await eventually { rig.service.calls.last == "unregister" })
        rig.preferences.notifySchedule = true
        rig.registry.preferencesChanged()
        #expect(await eventually { rig.service.registrations.count == 2 })
        await rig.registry.stop()
    }

    @Test func revokingThePermissionRemovesTheRegistration() async {
        let rig = make()
        #expect(await eventually { rig.service.registrations.count == 1 })
        rig.center.current = .denied
        await rig.registry.refresh()
        #expect(await eventually { rig.service.calls.contains("unregister") })
        #expect(rig.registry.permission == .denied)
        await rig.registry.stop()
    }

    @Test func aFailedRegistrationIsTriedAgain() async {
        let rig = make()
        rig.service.update { $0.failRegistrations = 1 }
        rig.registry.preferencesChanged()
        rig.preferences.notifySchedule = false
        rig.registry.preferencesChanged()
        #expect(await eventually { !rig.service.registrations.isEmpty })
        await rig.registry.stop()
    }

    @Test func signingOutRemovesTheRegistrationTheShownNotificationsAndTheBadge() async {
        let rig = make()
        #expect(await eventually { rig.service.registrations.count == 1 })
        await rig.registry.stop()
        #expect(rig.service.calls.last == "unregister")
        #expect(rig.center.removedAll == 1 && rig.center.badges.last == 0)
        rig.registry.tokenReceived("zz99")
        rig.registry.preferencesChanged()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.service.registrations.count == 1, "a stopped registry sends nothing more")
    }

    /// Holds the presence call that a chat coming to the front makes, so that it is still on its way.
    private func holdPresence(_ rig: Rig, _ screen: Screen) async {
        #expect(await eventually { rig.service.presences.first?.foreground == true })
        rig.service.update { $0.holdNextPresence = true }
        rig.tracker.shown(screen) { [weak screen] in screen?.id }
        #expect(await eventually { rig.service.isHoldingPresence })
    }

    /// A "foreground" that arrives after the "left" makes the server take the app for open and keep quiet.
    @Test("leaving reaches the server after a foreground call that is still on its way")
    func leavingWaitsForAnEarlierForegroundCall() async {
        let rig = make()
        let screen = Screen("s1")
        await holdPresence(rig, screen)
        let leaving = Task { await rig.registry.announceLeaving() }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.service.presences.count == 1, "the \"left\" waits for the call before it")
        rig.service.releasePresence()
        await leaving.value
        #expect(await eventually { rig.service.presences.map(\.foreground) == [true, true, false] })
        await rig.registry.stop()
    }

    @Test("leaving cancels a foreground call that is on its way, and \"left\" goes out although that call hangs")
    func leavingIsNotHeldUpByAHungForegroundCall() async {
        let rig = make()
        let screen = Screen("s1")
        await holdPresence(rig, screen)
        // Another "foreground", queued behind the one that hangs.
        let other = Screen("s2")
        rig.tracker.shown(other) { [weak other] in other?.id }
        try? await Task.sleep(for: .milliseconds(100))
        var left = false
        Task {
            await rig.registry.announceLeaving()
            left = true
        }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.service.presences.map(\.foreground) == [true], "\"left\" gives the cancelled call a moment to end")
        rig.timeUp.set()
        #expect(await eventually { left }, "\"left\" is held up by the hung call")
        #expect(rig.service.presences.map(\.foreground) == [true, false])
        rig.service.releasePresence()
        #expect(await eventually { rig.service.presences.count == 3 })
        #expect(rig.service.cancelledPresences == 1, "the request on its way was not cancelled")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.service.presences.count == 3, "the queued \"foreground\" was sent after the app left")
        await rig.registry.stop()
    }

    @Test("a server that hangs does not hold up sign-out")
    func signOutDoesNotWaitForAHungServer() async {
        let rig = make()
        let screen = Screen("s1")
        await holdPresence(rig, screen)
        rig.service.update { $0.holdNextRemoval = true }
        var stopped = false
        Task {
            await rig.registry.stop()
            stopped = true
        }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!stopped)
        rig.timeUp.set()
        #expect(await eventually { stopped }, "sign-out waits for the server")
        #expect(await eventually { rig.service.isHoldingRemoval }, "the removal is still asked for")
        #expect(rig.center.removedAll == 1)
        rig.service.releasePresence()
        rig.service.releaseRemoval()
    }

    @Test("sign-out removes the registration only after a presence call that is on its way was answered")
    func signOutWaitsForAPresenceCallOnItsWay() async {
        let rig = make()
        let screen = Screen("s1")
        await holdPresence(rig, screen)
        let stopped = Task { await rig.registry.stop() }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!rig.service.calls.contains("unregister"), "the removal overtook the presence call")
        rig.service.releasePresence()
        await stopped.value
        #expect(await eventually { rig.service.presences.last?.open == ["s1"] })
        #expect(rig.service.calls.last == "unregister")
    }

    @Test("switching everything off removes the registration only after a presence call that is on its way was answered")
    func switchingOffWaitsForAPresenceCallOnItsWay() async {
        let rig = make()
        let screen = Screen("s1")
        await holdPresence(rig, screen)
        rig.preferences.notifyNeedsInput = false
        rig.preferences.notifyFinished = false
        rig.preferences.notifyOtherClient = false
        rig.preferences.notifySchedule = false
        rig.registry.preferencesChanged()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!rig.service.calls.contains("unregister"), "the removal overtook the presence call")
        rig.service.releasePresence()
        #expect(await eventually { rig.service.presences.last?.open == ["s1"] })
        #expect(await eventually { rig.service.calls.last == "unregister" })
        await rig.registry.stop()
    }

    @Test("no presence call starts while a removal is on its way")
    func nothingIsAnnouncedDuringARemoval() async {
        let rig = make()
        let screen = Screen("s1")
        #expect(await eventually { rig.service.presences.first?.foreground == true })
        rig.service.update { $0.holdNextRemoval = true }
        rig.preferences.notifyNeedsInput = false
        rig.preferences.notifyFinished = false
        rig.preferences.notifyOtherClient = false
        rig.preferences.notifySchedule = false
        rig.registry.preferencesChanged()
        #expect(await eventually { rig.service.isHoldingRemoval })
        let announced = rig.service.presences.count
        rig.tracker.shown(screen) { [weak screen] in screen?.id }
        await rig.registry.announceLeaving()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.service.presences.count == announced, "announced while the registration was being removed")
        rig.service.releaseRemoval()
        #expect(await eventually { !rig.registry.isRegistered })
        await rig.registry.stop()
    }

    // MARK: Asking for permission

    @Test func permissionIsNotAskedAtLaunch() async {
        let rig = make(permission: .notDetermined)
        await rig.registry.refresh(force: true)
        #expect(rig.center.promptCount == 0 && rig.registry.permission == .notDetermined)
        await rig.registry.stop()
    }

    @Test func theFirstRunningTurnOnACapableServerAsksOnce() async {
        let rig = make(permission: .notDetermined)
        await rig.registry.turnStarted()
        #expect(rig.center.promptCount == 1 && rig.asked.asked && rig.registry.permission == .allowed)
        #expect(await eventually { rig.service.registrations.count == 1 }, "allowed: registered right away")
        await rig.registry.turnStarted()
        #expect(rig.center.promptCount == 1)
        await rig.registry.stop()
    }

    @Test func aTurnOnAServerThatCannotSendNotificationsAsksNothing() async {
        let rig = make(permission: .notDetermined, availability: .unavailable)
        await rig.registry.turnStarted()
        #expect(rig.center.promptCount == 0 && !rig.asked.asked)
        await rig.registry.stop()
    }

    @Test func aUserWhoWasAskedBeforeIsNotAskedAgainByATurn() async {
        let rig = make(permission: .notDetermined, hasAsked: true)
        await rig.registry.turnStarted()
        #expect(rig.center.promptCount == 0)
        await rig.registry.stop()
    }

    @Test func aRefusalIsRememberedAndTheServerHearsNothing() async {
        let rig = make(permission: .notDetermined)
        rig.center.grants = false
        await rig.registry.turnStarted()
        #expect(rig.registry.permission == .denied && !rig.service.calls.contains("register"))
        await rig.registry.turnStarted()
        #expect(rig.center.promptCount == 1)
        await rig.registry.stop()
    }

    @Test func theSettingsRowAsksOnDemand() async {
        let rig = make(permission: .notDetermined, hasAsked: true)
        await rig.registry.requestPermission()
        #expect(rig.center.promptCount == 1 && rig.registry.permission == .allowed)
        await rig.registry.requestPermission()
        #expect(rig.center.promptCount == 1, "the system prompt is shown once")
        await rig.registry.stop()
    }

    @Test func theGatewaysFirstTurnStartsThePrompt() async {
        let rig = make(permission: .notDetermined)
        let (events, continuation) = AsyncStream.makeStream(of: GatewayEvent.self)
        rig.registry.start(token: "ab12", turns: events)
        continuation.yield(GatewayEvent(sessionID: "rt", kind: .sessionsChanged))
        continuation.yield(GatewayEvent(sessionID: "rt", kind: .messageStart(turnID: "t1")))
        #expect(await eventually { rig.center.promptCount == 1 })
        continuation.finish()
        await rig.registry.stop()
    }

    // MARK: The foreground lease

    @Test func theLeaseNamesTheChatsInFrontAndFollowsThem() async {
        let rig = make()
        #expect(await eventually { rig.service.presences.first?.foreground == true })
        let screen = Screen("s1")
        rig.tracker.shown(screen) { [weak screen] in screen?.id }
        #expect(await eventually { rig.service.presences.last?.open == ["s1"] })
        let other = Screen("s2")
        rig.tracker.shown(other) { [weak other] in other?.id }
        #expect(await eventually { rig.service.presences.last?.open == ["s1", "s2"] })
        rig.tracker.hidden(screen)
        #expect(await eventually { rig.service.presences.last?.open == ["s2"] })
        await rig.registry.stop()
    }

    @Test func leavingTheAppAnnouncesItAndEmptiesTheLease() async {
        let rig = make()
        let screen = Screen("s1")
        rig.tracker.shown(screen) { [weak screen] in screen?.id }
        #expect(await eventually { rig.service.presences.last?.open == ["s1"] })
        await rig.registry.announceLeaving()
        #expect(rig.service.presences.last?.foreground == false && rig.service.presences.last?.open.isEmpty == true)
        await rig.registry.stop()
    }

    @Test func noLeaseIsKeptWithoutARegistration() async {
        let rig = make(permission: .denied)
        let screen = Screen("s1")
        rig.tracker.shown(screen) { [weak screen] in screen?.id }
        rig.registry.setForeground(true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.service.presences.isEmpty)
        await rig.registry.stop()
    }

    @Test func openingAChatClearsItsShownNotifications() async {
        let rig = make()
        let screen = Screen("s1")
        rig.tracker.shown(screen) { [weak screen] in screen?.id }
        #expect(await eventually { rig.center.removedThreads == ["s1"] })
        await rig.registry.stop()
    }

    @Test func aChatShownWhileTheAppIsAwayClearsNothing() async {
        let rig = make(isForeground: false)
        let screen = Screen("s1")
        rig.tracker.shown(screen) { [weak screen] in screen?.id }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.center.removedThreads.isEmpty)
        await rig.registry.stop()
    }

    // MARK: Local notices

    @Test func anAnswerThatNeedsTheAppIsPostedAsALocalNoticeThatOpensTheChat() async {
        let rig = make()
        let payload = NotificationPayload(
            event: .needsInput, session: "s1", profile: "atlas", server: "srv-1", url: URL(string: "hermes://chat?session=s1&profile=atlas")
        )
        rig.registry.postNeedsApp(for: payload, text: "This command has to be allowed in the app.")
        #expect(rig.center.local.first?.title == "Open Hermes to answer" && rig.center.local.first?.thread == "s1")
        #expect(rig.center.local.first?.url == "hermes://chat?session=s1&profile=atlas")
        await rig.registry.stop()
    }
}
