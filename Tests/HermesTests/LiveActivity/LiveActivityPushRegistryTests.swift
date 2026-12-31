import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Records every call the registry makes to the server plugin; the answers are scripted.
final class FakePushService: LiveActivityPushServicing, @unchecked Sendable {  // guarded by `lock`
    enum Call: Equatable {
        case probe
        case register(LiveActivityRegistration)
        case unregister(String)
        case pushToStart(String)
        case removePushToStart
        case presence(foreground: Bool)
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var availabilityValue: LiveActivityPushAvailability
    private var failures = 0
    private var probeFails = false
    /// The next presence call is received only after `releasePresence()`: a request that is slow on its way.
    private var holdsPresence = false
    private var heldPresence: CheckedContinuation<Void, Never>?
    private var cancelled = 0
    /// The held presence calls whose request the app had cancelled by the time they were released.
    var cancelledPresences: Int { lock.withLock { cancelled } }
    /// The next removal of an activity waits for `releaseRemoval()`: a server that hangs.
    private var holdsRemoval = false
    private var heldRemoval: CheckedContinuation<Void, Never>?
    var isHoldingRemoval: Bool { lock.withLock { heldRemoval != nil } }
    func holdNextRemoval() { lock.withLock { holdsRemoval = true } }
    func releaseRemoval() {
        lock.withLock {
            heldRemoval?.resume()
            heldRemoval = nil
        }
    }
    var isHoldingPresence: Bool { lock.withLock { heldPresence != nil } }
    func holdNextPresence() { lock.withLock { holdsPresence = true } }
    func releasePresence() {
        lock.withLock {
            heldPresence?.resume()
            heldPresence = nil
        }
    }

    init(availability: LiveActivityPushAvailability = .ready(pushToStart: true)) {
        availabilityValue = availability
    }

    var calls: [Call] { lock.withLock { recorded } }
    var registrations: [LiveActivityRegistration] { calls.compactMap { if case let .register(r) = $0 { r } else { nil } } }
    var presence: [Bool] { calls.compactMap { if case let .presence(foreground) = $0 { foreground } else { nil } } }

    func setAvailability(_ value: LiveActivityPushAvailability) { lock.withLock { availabilityValue = value } }
    /// The next `count` registration calls fail with a server error.
    func failNext(_ count: Int) { lock.withLock { failures = count } }
    func failProbe(_ value: Bool) { lock.withLock { probeFails = value } }

    private func record(_ call: Call) throws {
        let shouldFail: Bool = lock.withLock {
            recorded.append(call)
            if failures > 0, case .register = call { failures -= 1; return true }
            return false
        }
        if shouldFail { throw DashboardError.http(status: 500, detail: "boom") }
    }

    func liveActivityPushAvailability() async throws -> LiveActivityPushAvailability {
        try record(.probe)
        if lock.withLock({ probeFails }) { throw DashboardError.unreachable("offline") }
        return lock.withLock { availabilityValue }
    }

    func registerLiveActivity(_ registration: LiveActivityRegistration) async throws { try record(.register(registration)) }
    func unregisterLiveActivity(id: String) async throws {
        let hold = lock.withLock {
            defer { holdsRemoval = false }
            return holdsRemoval
        }
        if hold { await withCheckedContinuation { continuation in lock.withLock { heldRemoval = continuation } } }
        try record(.unregister(id))
    }
    func registerPushToStart(deviceID: String, token: String, environment: PushEnvironment, bundleID: String) async throws {
        try record(.pushToStart(token))
    }
    func unregisterPushToStart(deviceID: String) async throws { try record(.removePushToStart) }
    func liveActivityPresence(deviceID: String, foreground: Bool, activityIDs: [String]) async throws {
        let hold = lock.withLock {
            defer { holdsPresence = false }
            return holdsPresence
        }
        if hold {
            await withCheckedContinuation { continuation in lock.withLock { heldPresence = continuation } }
            if Task.isCancelled { lock.withLock { cancelled += 1 } }
        }
        try record(.presence(foreground: foreground))
    }
}

func pushState(
    chatID: String? = "20261120_101010_abcdef", title: String = "Fix the build", agent: String = "Atlas", profile: String? = "atlas"
) -> TurnActivityAttributes.ContentState {
    TurnActivityAttributes.ContentState(
        phase: .thinking, chatID: chatID, profile: profile, chatTitle: title, agentName: agent, avatarFile: "atlas.png",
        step: "Thinking", symbol: "brain"
    )
}

@Suite("Live Activity push registry")
@MainActor
struct LiveActivityPushRegistryTests {
    private let token = Data([0xAB, 0xCD, 0x01, 0x02])

    private func make(
        _ service: FakePushService?,
        foreground: Bool = true,
        cached: LiveActivityPushAvailability = .unknown,
        sleep: @escaping Sleep = { _ in try await Task.sleep(for: .seconds(3600)) }
    ) -> LiveActivityPushRegistry {
        LiveActivityPushRegistry(
            service: service, deviceID: "device-1", environment: .sandbox, bundleID: "xyz.kuvshynov.hermes", isForeground: foreground,
            cached: cached, sleep: sleep
        )
    }

    @Test func aServerWithoutThePluginIsLeftAlone() async throws {
        let service = FakePushService(availability: .unavailable)
        let registry = make(service)
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        registry.pushToStartToken(Data([1, 2, 3]))
        registry.setForeground(false)
        await registry.announceLeaving()
        try await Task.sleep(for: .milliseconds(50))
        #expect(registry.availability == .unavailable)
        #expect(service.calls == [.probe], "nothing but the status question is ever sent")
        #expect(!registry.covers(activityID: "A1"))
    }

    @Test func aRegistryWithoutAServiceNeverTalksAndSaysUnavailable() async throws {
        let registry = make(nil)
        #expect(registry.availability == .unavailable)
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        await registry.clear()
        #expect(registry.availability == .unavailable)
    }

    @Test func anActivityIsRegisteredOnceItHasATokenAndAChat() async throws {
        let service = FakePushService()
        let registry = make(service)
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(chatID: nil), showTools: true)
        registry.token(token, for: "A1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.registrations.isEmpty, "a chat the server has not named yet cannot be matched to its turn")

        registry.activity(id: "A1", state: pushState(), showTools: false)
        #expect(await eventually { service.registrations.count == 1 })
        let registration = try #require(service.registrations.first)
        #expect(registration.activityID == "A1" && registration.deviceID == "device-1")
        #expect(registration.sessionID == "20261120_101010_abcdef" && registration.profile == "atlas")
        #expect(registration.pushToken == "abcd0102", "the token goes as lower-case hex")
        #expect(registration.environment == .sandbox && registration.bundleID == "xyz.kuvshynov.hermes" && !registration.showTools)
        #expect(registration.base == .init(
            chatTitle: "Fix the build", agentName: "Atlas", avatarFile: "atlas.png", chatID: "20261120_101010_abcdef", profile: "atlas"
        ))
        // The fake records the call before the registry's await returns and confirms it.
        #expect(await eventually { registry.covers(activityID: "A1") })
    }

    /// A "foreground" still on its way when the app leaves must not arrive after the "left": the server would take the app for
    /// open for another 45 s and keep quiet about a turn that finishes.
    @Test func leavingIsNotOvertakenByAnEarlierForegroundCall() async throws {
        let service = FakePushService()
        let registry = make(service, foreground: true)
        await registry.probe(force: true)
        service.holdNextPresence()
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        #expect(await eventually { service.isHoldingPresence })
        let leaving = Task { await registry.announceLeaving() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.presence.isEmpty, "the \"left\" waits for the call before it")
        service.releasePresence()
        await leaving.value
        #expect(await eventually { service.presence == [true, false] })
    }

    @Test func leavingIsNotHeldUpByAHungForegroundCall() async throws {
        let service = FakePushService()
        let (timeUp, ran) = AsyncStream.makeStream(of: Void.self)
        let registry = make(service, sleep: { duration in
            if duration == PresenceCalls.cancelWait { for await _ in timeUp {} } else { try await Task.sleep(for: .seconds(3600)) }
        })
        await registry.probe(force: true)
        service.holdNextPresence()
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        #expect(await eventually { service.isHoldingPresence })
        // What leaving the app does: both calls, in this order.
        registry.setForeground(false)
        var left = false
        Task {
            await registry.announceLeaving()
            left = true
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.presence.isEmpty, "\"left\" gives the cancelled call a moment to end")
        ran.finish()
        #expect(await eventually { left }, "\"left\" is held up by the hung call")
        #expect(service.presence == [false])
        service.releasePresence()
        #expect(await eventually { service.cancelledPresences == 1 }, "the request on its way was not cancelled")
    }

    @Test func clearingDoesNotWaitForAHungServer() async throws {
        let service = FakePushService()
        let (timeUp, ran) = AsyncStream.makeStream(of: Void.self)
        let registry = make(service, sleep: { duration in
            if duration == LiveActivityPushRegistry.stopWait { for await _ in timeUp {} } else { try await Task.sleep(for: .seconds(3600)) }
        })
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        #expect(await eventually { registry.covers(activityID: "A1") })
        service.holdNextRemoval()
        var cleared = false
        Task {
            await registry.clear()
            cleared = true
        }
        #expect(await eventually { service.isHoldingRemoval })
        #expect(!cleared)
        ran.finish()
        #expect(await eventually { cleared }, "sign-out waits for the server")
        service.releaseRemoval()
        #expect(await eventually { service.calls.contains(.unregister("A1")) })
    }

    @Test func theAppSaysItIsOpenBeforeTheServerLearnsOfTheActivity() async throws {
        let service = FakePushService()
        let registry = make(service, foreground: true)
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        // The fake records a call before the registry's await returns: wait for the registry to have seen the answer too.
        #expect(await eventually { service.registrations.count == 1 && registry.covers(activityID: "A1") })
        let order = service.calls.filter { $0 != .probe }
        #expect(order.first == .presence(foreground: true), "the lease first: the server must not catch up an activity the app updates")
    }

    @Test func aNewTitleOrATokenRotationIsSentAgainAndAnUnchangedOneIsNot() async throws {
        let service = FakePushService()
        let registry = make(service)
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        #expect(await eventually { service.registrations.count == 1 })

        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        registry.activity(id: "A1", state: pushState(title: "Fix the build, again"), showTools: true)
        #expect(await eventually { service.registrations.count == 2 })
        registry.token(Data([9, 9]), for: "A1")
        #expect(await eventually { service.registrations.count == 3 })
        #expect(service.registrations.map(\.pushToken) == ["abcd0102", "abcd0102", "0909"])
        #expect(service.registrations[1].base.chatTitle == "Fix the build, again")
    }

    @Test func endingAnActivityUnregistersIt() async throws {
        let service = FakePushService()
        let registry = make(service)
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        #expect(await eventually { registry.covers(activityID: "A1") })
        registry.ended(id: "A1")
        #expect(await eventually { service.calls.contains(.unregister("A1")) })
        // The fake records the call before the registry's await returns and forgets the confirmation.
        #expect(await eventually { !registry.covers(activityID: "A1") })
    }

    @Test func aFailedRegistrationIsRetriedLater() async throws {
        let service = FakePushService()
        service.failNext(1)
        let (stream, retry) = AsyncStream<Void>.makeStream()
        let registry = make(service, sleep: { duration in
            if duration == LiveActivityPushRegistry.retryDelay { for await _ in stream { return } }
            try await Task.sleep(for: .seconds(3600))
        })
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        #expect(await eventually { service.registrations.count == 1 })
        #expect(!registry.covers(activityID: "A1"))
        retry.yield()
        #expect(await eventually { service.registrations.count == 2 && registry.covers(activityID: "A1") })
    }

    @Test func theForegroundLeaseIsRenewedWhileTheAppIsOpenAndAnnouncedGoneWhenItLeaves() async throws {
        let service = FakePushService()
        let (stream, tick) = AsyncStream<Void>.makeStream()
        let registry = make(service, sleep: { duration in
            if duration == LiveActivityPushRegistry.renewal { for await _ in stream { return } }
            try await Task.sleep(for: .seconds(3600))
        })
        await registry.probe(force: true)
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        // The registration's own lease and the renewal loop's first one may both land before the first poll: "at least".
        #expect(await eventually { service.presence.count >= 1 })
        tick.yield()
        #expect(await eventually { service.presence.count >= 2 }, "renewed")
        registry.setForeground(false)
        await registry.announceLeaving()
        #expect(service.presence.last == false)
        // A renewal that was already on its way when the app left may still be recorded: let it land before counting.
        try await Task.sleep(for: .milliseconds(100))
        let count = service.presence.count
        tick.yield()
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.presence.count == count, "no renewals once the app has left")
    }

    @Test func pushToStartFollowsTheSwitchAndNeedsAServerThatCanStart() async throws {
        let service = FakePushService(availability: .ready(pushToStart: false))
        let registry = make(service)
        await registry.probe(force: true)
        registry.pushToStartToken(Data([0xFF, 0x00]))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!service.calls.contains(.pushToStart("ff00")), "this server cannot start activities")

        service.setAvailability(.ready(pushToStart: true))
        await registry.probe(force: true)
        #expect(await eventually { service.calls.contains(.pushToStart("ff00")) })
        registry.setPushToStartWanted(false)
        #expect(await eventually { service.calls.contains(.removePushToStart) })
    }

    @Test func clearingRemovesEverythingTheServerKnows() async throws {
        let service = FakePushService()
        let registry = make(service)
        await registry.probe(force: true)
        registry.pushToStartToken(Data([1, 2]))
        registry.activity(id: "A1", state: pushState(), showTools: true)
        registry.token(token, for: "A1")
        #expect(await eventually { service.registrations.count == 1 && service.calls.contains(.pushToStart("0102")) })
        await registry.clear()
        #expect(service.calls.contains(.unregister("A1")))
        #expect(service.calls.last == .removePushToStart || service.calls.contains(.removePushToStart))
    }

    @Test func theLastAnswerIsRememberedAndAServerThatCannotBeReachedChangesNothing() async throws {
        let service = FakePushService()
        var remembered: [LiveActivityPushAvailability] = []
        let registry = LiveActivityPushRegistry(
            service: service, cached: .ready(pushToStart: true), sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            remember: { remembered.append($0) }
        )
        #expect(registry.availability == .ready(pushToStart: true), "Settings draws the remembered words on the first frame")
        service.failProbe(true)
        await registry.probe(force: true)
        #expect(registry.availability == .ready(pushToStart: true) && remembered.isEmpty)
        service.failProbe(false)
        service.setAvailability(.unavailable)
        await registry.probe(force: true)
        #expect(registry.availability == .unavailable && remembered == [.unavailable])
    }

    @Test func settingsWordsEachState() {
        #expect(LiveActivityPushAvailability.ready(pushToStart: true).settingsText == "On (server)")
        #expect(LiveActivityPushAvailability.unavailable.settingsText == "Not available on this server")
        #expect(LiveActivityPushAvailability.notReady(problems: ["x"]).settingsText == "Not set up on this server")
        #expect(LiveActivityPushAvailability.unknown.settingsText == "Checking…")
        for value in [LiveActivityPushAvailability.unavailable, .ready(pushToStart: true), .ready(pushToStart: false), .unknown] {
            #expect(LiveActivityPushAvailability(cacheValue: value.cacheValue) == value)
        }
    }
}
