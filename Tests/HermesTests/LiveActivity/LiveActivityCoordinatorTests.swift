import Foundation
import HermesCore
import Testing
import UIKit
@testable import Hermes

@MainActor
private final class FakeActivityHost: ActivityHosting {
    var areActivitiesEnabled = true
    private(set) var activities: [HostedActivity] = []
    private(set) var ended: [(id: String, state: TurnActivityAttributes.ContentState, dismissAt: Date?)] = []
    private(set) var startedWithPushToken = false
    private var counter = 0
    private var tokenStreams: [String: AsyncStream<Data>.Continuation] = [:]
    private var pushToStartStream: AsyncStream<Data>.Continuation?
    private var appearanceStream: AsyncStream<String>.Continuation?

    func start(attributes: TurnActivityAttributes, state: TurnActivityAttributes.ContentState, staleDate: Date) throws -> String {
        counter += 1
        startedWithPushToken = true
        let id = "activity-\(counter)"
        activities.append(HostedActivity(id: id, attributes: attributes, state: state, isActive: true))
        return id
    }

    func update(id: String, state: TurnActivityAttributes.ContentState, staleDate: Date?, alert: ActivityAlert?) async {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities[index].state = state
    }

    /// Like ActivityKit: an activity ended with a date stays listed (and on the Lock Screen), one ended with none is gone.
    func end(id: String, state: TurnActivityAttributes.ContentState, dismissAt: Date?) async {
        ended.append((id, state, dismissAt))
        if dismissAt == nil {
            activities.removeAll { $0.id == id }
        } else if let index = activities.firstIndex(where: { $0.id == id }) {
            activities[index].state = state
            activities[index].isActive = false
        }
    }

    /// The server's push finished the activity: the alerting update and the end.
    func finishFromPush(_ id: String) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities[index].state.phase = .done
        activities[index].isActive = false
    }

    func pushTokens(of id: String) -> AsyncStream<Data> {
        AsyncStream { tokenStreams[id] = $0 }
    }

    func pushToStartTokens() -> AsyncStream<Data> {
        AsyncStream { pushToStartStream = $0 }
    }

    func activityAppearances() -> AsyncStream<String> {
        AsyncStream { appearanceStream = $0 }
    }

    func emitToken(_ token: Data, for id: String) { tokenStreams[id]?.yield(token) }
    func emitPushToStartToken(_ token: Data) { pushToStartStream?.yield(token) }

    /// An activity the system opened from a push while this process was not running or suspended.
    @discardableResult
    func openFromPush(state: TurnActivityAttributes.ContentState, startedAt: Date) -> String {
        counter += 1
        let id = "activity-\(counter)"
        activities.append(HostedActivity(id: id, attributes: TurnActivityAttributes(startedAt: startedAt), state: state, isActive: true))
        appearanceStream?.yield(id)
        return id
    }
}

@MainActor
private final class FakeBackgroundTasks: BackgroundTasking {
    private(set) var expirations: [@MainActor () -> Void] = []

    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        expirations.append(expiration)
        return UIBackgroundTaskIdentifier(rawValue: 1)
    }

    func end(_ task: UIBackgroundTaskIdentifier) {}

    /// The system takes the background time back.
    func expireAll() { expirations.forEach { $0() } }
}

@Suite("Live Activity coordinator")
@MainActor
struct LiveActivityCoordinatorTests {
    private func make(
        gateway: FakeGateway, host: FakeActivityHost, preferences: Preferences = Preferences(defaults: TestDefaults.make())
    ) -> LiveActivityCoordinator {
        LiveActivityCoordinator(
            gateway: gateway, host: host, preferences: preferences,
            isActive: true, canStart: { true }, backgroundTasks: FakeBackgroundTasks(),
            // Only the start delay (8 s) passes at once; the heartbeat and the connect timeouts really wait.
            sleep: { duration in if duration != .seconds(8) { try await Task.sleep(for: duration) } },
            storedIDLookup: { $0 == "rt" ? "stored1" : nil },
            identity: { _, title in .init(title: title ?? "Chat", agentName: "Hermes", avatarFile: nil, profile: nil) }
        )
    }

    /// The server restarted mid-turn: no event ever says the turn ended, so the socket coming back is the only cue.
    @Test func reconnectEndsTheActivityOfATurnThatDiedWithTheServer() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let coordinator = make(gateway: gateway, host: host)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })

        gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        gateway.setConnectionState(.connected)

        #expect(await eventually { host.activities.first?.isActive == false })
        #expect(host.ended.first?.state.phase == .done)
        #expect(host.ended.first?.state.step == "Ended", "nothing saw how it ended: not \"Finished\"")
        // Stops the heartbeat and every timer the injected sleep really waits for.
        await coordinator.stop()
    }

    @Test func reconnectKeepsTheActivityOfATurnThatStillRuns() async throws {
        let gateway = FakeGateway()
        gateway.update { $0.resumeRunning = true }
        let host = FakeActivityHost()
        let coordinator = make(gateway: gateway, host: host)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })

        gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        gateway.setConnectionState(.connected)

        #expect(await eventually { gateway.calls.contains("resume(stored1)") })
        // The server's answer is handled after the call is seen: wait until the reconcile is over before asserting what it
        // left behind (right after the call, "one activity and none ended" is true whatever the reply does with it).
        #expect(await eventually { !coordinator.isReconciling })
        #expect(host.activities.count == 1)
        #expect(host.ended.isEmpty)
        await coordinator.stop()
    }

    /// "Show Tool Calls" off: the Lock Screen names no tool either, and the switch rewrites a running activity at once.
    @Test func theStepNamesNoToolWhileToolCallsAreHidden() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let preferences = Preferences(defaults: TestDefaults.make())
        let coordinator = make(gateway: gateway, host: host, preferences: preferences)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        let start = ToolStart(toolID: "c1", name: "terminal", context: "sleep 12", args: .object(["command": .string("sleep 12")]))
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .toolStart(start)))
        #expect(await eventually { host.activities.first?.state.step == "Running sleep 12" })

        preferences.showToolActivity = false
        #expect(await eventually { host.activities.first?.state.step == "Working" })
        #expect(host.activities.first?.state.phase == .tool)
        #expect(host.activities.first?.state.symbol == "gearshape")

        preferences.showToolActivity = true
        #expect(await eventually { host.activities.first?.state.step == "Running sleep 12" })
        await coordinator.stop()
    }

    // MARK: Server pushes

    private func makePush(
        _ service: FakePushService?, host: FakeActivityHost, gateway: FakeGateway, background: FakeBackgroundTasks = FakeBackgroundTasks()
    ) -> (LiveActivityCoordinator, LiveActivityPushRegistry) {
        let registry = LiveActivityPushRegistry(
            service: service, deviceID: "device-1", environment: .sandbox, bundleID: "xyz.kuvshynov.hermes", isForeground: true,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        let coordinator = LiveActivityCoordinator(
            gateway: gateway, host: host, preferences: Preferences(defaults: TestDefaults.make()),
            isActive: true, canStart: { true }, backgroundTasks: background,
            sleep: { duration in if duration != .seconds(8) { try await Task.sleep(for: duration) } },
            serverPush: registry, storedIDLookup: { $0 == "rt" ? "stored1" : nil },
            identity: { _, title in .init(title: title ?? "Chat", agentName: "Atlas", avatarFile: "atlas.png", profile: "atlas") }
        )
        return (coordinator, registry)
    }

    @Test func anActivityIsStartedWithAPushTokenAndRegisteredWithTheServer() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let service = FakePushService()
        let (coordinator, registry) = makePush(service, host: host, gateway: gateway)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers && registry.availability.isReady })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        #expect(host.startedWithPushToken, "ActivityKit is asked for a push token")

        host.emitToken(Data([0xAB, 0xCD]), for: "activity-1")
        #expect(await eventually { service.registrations.count == 1 })
        let registration = try #require(service.registrations.first)
        #expect(registration.activityID == "activity-1" && registration.sessionID == "stored1" && registration.profile == "atlas")
        #expect(registration.pushToken == "abcd" && registration.base.agentName == "Atlas" && registration.base.avatarFile == "atlas.png")

        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageComplete(MessageCompletion(text: "Done.", status: .complete))))
        #expect(await eventually { host.activities.first?.isActive == false })
        #expect(await eventually { service.calls.contains(.unregister("activity-1")) }, "the server forgets a finished activity")
        await coordinator.stop()
    }

    // MARK: Finished activities

    private let fourHours: TimeInterval = 4 * 3600

    /// A running turn with an activity, its token registered with the server.
    private func running(
        background: FakeBackgroundTasks = FakeBackgroundTasks()
    ) async -> (FakeGateway, FakeActivityHost, FakePushService, LiveActivityCoordinator, LiveActivityPushRegistry) {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let service = FakePushService()
        let (coordinator, registry) = makePush(service, host: host, gateway: gateway, background: background)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers && registry.availability.isReady })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        host.emitToken(Data([0xAB]), for: "activity-1")
        #expect(await eventually { registry.covers(activityID: "activity-1") })
        return (gateway, host, service, coordinator, registry)
    }

    private func finish(_ gateway: FakeGateway, status: MessageCompletion.Status = .complete) {
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageComplete(MessageCompletion(text: "Done.", status: status))))
    }

    @Test func aFinishedActivityStaysFourHoursWhenTheAppEndsIt() async throws {
        let (gateway, host, _, coordinator, _) = await running()
        let before = Date()
        finish(gateway)
        #expect(await eventually { !host.ended.isEmpty })
        let dismissAt = try #require(host.ended.first?.dismissAt)
        #expect(abs(dismissAt.timeIntervalSince(before) - fourHours) < 60)
        await coordinator.stop()
    }

    @Test func openingTheChatRemovesItsFinishedActivityOnly() async {
        let (gateway, host, _, coordinator, _) = await running()
        coordinator.chatOpened("stored1")
        #expect(host.activities.first?.isActive == true, "a running turn's activity stays")
        finish(gateway)
        #expect(await eventually { host.activities.first?.isActive == false })
        coordinator.chatOpened("another chat")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(host.activities.count == 1)
        coordinator.chatOpened("stored1")
        #expect(await eventually { host.activities.isEmpty })
        await coordinator.stop()
    }

    @Test func aChatInFrontKeepsNoFinishedActivity() async {
        let (gateway, host, _, coordinator, _) = await running()
        coordinator.chatsInFront = { ["stored1"] }
        finish(gateway)
        #expect(await eventually { !host.ended.isEmpty })
        #expect(host.activities.isEmpty)
        await coordinator.stop()
    }

    @Test func comingBackToAnOpenChatRemovesWhatTheServerFinished() async {
        let (_, host, service, coordinator, _) = await running()
        coordinator.chatsInFront = { ["stored1"] }
        coordinator.scenePhaseChanged(isActive: false)
        host.finishFromPush("activity-1")
        coordinator.scenePhaseChanged(isActive: true)
        #expect(await eventually { host.activities.isEmpty })
        #expect(!service.calls.contains(.unregister("activity-1")))
        await coordinator.stop()
    }

    /// Just after leaving the server alerts on the activity. An end from here would swallow that alert, and taking the
    /// registration away makes the plugin send its notification as well: two alerts for one finish.
    @Test func afterLeavingTheServerFinishesTheActivityItPushesTo() async {
        let (gateway, host, service, coordinator, registry) = await running()
        coordinator.scenePhaseChanged(isActive: false)
        finish(gateway)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(host.ended.isEmpty, "the end is the server's")
        host.finishFromPush("activity-1")
        coordinator.scenePhaseChanged(isActive: true)
        #expect(await eventually { !registry.covers(activityID: "activity-1") })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(host.ended.isEmpty)
        #expect(!service.calls.contains(.unregister("activity-1")), "a removal would release the server's claim on the alert")
        await coordinator.stop()
    }

    /// The server's push can be late (it waits for reports and retries): ending here would make ActivityKit drop its alert.
    @Test func awayTheAppNeverEndsAnActivityTheServerPushesTo() async {
        let (gateway, host, service, coordinator, _) = await running()
        coordinator.scenePhaseChanged(isActive: false)
        finish(gateway)
        try? await Task.sleep(for: .seconds(1))
        #expect(host.ended.isEmpty)
        #expect(!service.calls.contains(.unregister("activity-1")))

        // Back in front with no push received: the app ends it itself.
        coordinator.scenePhaseChanged(isActive: true)
        #expect(await eventually { host.activities.first?.isActive == false })
        #expect(host.ended.first?.state.phase == .done)
        #expect(await eventually { service.calls.contains(.unregister("activity-1")) })
        await coordinator.stop()
    }

    @Test func aRelaunchLeavesAFinishedActivityWhereItIs() async {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let id = host.openFromPush(state: pushState(chatID: "stored1"), startedAt: Date())
        host.finishFromPush(id)
        let coordinator = make(gateway: gateway, host: host)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(host.ended.isEmpty && host.activities.count == 1)
        await coordinator.stop()
    }

    @Test func aServerWithoutThePluginSeesNothingAndTheUserSeesNoError() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let service = FakePushService(availability: .unavailable)
        let (coordinator, registry) = makePush(service, host: host, gateway: gateway)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers && registry.availability == .unavailable })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        host.emitToken(Data([1]), for: "activity-1")
        host.emitPushToStartToken(Data([2]))
        coordinator.scenePhaseChanged(isActive: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.calls.allSatisfy { $0 == .probe }, "only the status question: no registration, no presence")
        #expect(host.activities.first?.state.notice == nil)
        await coordinator.stop()
    }

    @Test func leavingTheAppHandsTheActivityToTheServerAndComingBackTakesItBack() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let service = FakePushService()
        let (coordinator, registry) = makePush(service, host: host, gateway: gateway)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers && registry.availability.isReady })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        host.emitToken(Data([0xAB]), for: "activity-1")
        #expect(await eventually { service.presence.first == true && service.registrations.count == 1 })

        coordinator.scenePhaseChanged(isActive: false)
        #expect(await eventually { service.presence.last == false })
        coordinator.scenePhaseChanged(isActive: true)
        #expect(await eventually { service.presence.count >= 3 && service.presence.last == true })
        await coordinator.stop()
    }

    @Test func anActivityTheServerKeepsFreshIsNotMarkedPausedWhenBackgroundTimeRunsOut() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let service = FakePushService()
        let background = FakeBackgroundTasks()
        let (coordinator, registry) = makePush(service, host: host, gateway: gateway, background: background)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers && registry.availability.isReady })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        host.emitToken(Data([0xAB]), for: "activity-1")
        #expect(await eventually { registry.covers(activityID: "activity-1") })
        coordinator.scenePhaseChanged(isActive: false)
        #expect(await eventually { background.expirations.count >= 1 })

        background.expireAll()
        try await Task.sleep(for: .milliseconds(100))
        #expect(host.activities.first?.state.notice == nil, "the server pushes: no \"Updates paused\"")
        await coordinator.stop()
    }

    @Test func withoutServerPushesTheSameExpiryStillSaysUpdatesPaused() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let background = FakeBackgroundTasks()
        let (coordinator, _) = makePush(nil, host: host, gateway: gateway, background: background)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        coordinator.scenePhaseChanged(isActive: false)
        #expect(await eventually { background.expirations.count >= 1 })
        background.expireAll()
        #expect(await eventually { host.activities.first?.state.notice == "Updates paused. Open Hermes to refresh." })
        await coordinator.stop()
    }

    @Test func anActivityAPushOpenedIsAdoptedAndItsTokenRegistered() async throws {
        let gateway = FakeGateway()
        gateway.update { $0.resumeRunning = true }
        let host = FakeActivityHost()
        let service = FakePushService()
        let (coordinator, registry) = makePush(service, host: host, gateway: gateway)
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers && registry.availability.isReady })

        // The system opened this activity from a push-to-start while the app was suspended.
        let opened = host.openFromPush(
            state: pushState(chatID: "stored1"), startedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(await eventually { gateway.calls.contains("resume(stored1)") })
        host.emitToken(Data([0xEE]), for: opened)
        #expect(await eventually { service.registrations.map(\.activityID) == [opened] })
        #expect(coordinator.activityCount == 1)
        #expect(host.ended.isEmpty)
        await coordinator.stop()
    }

    /// A turn another client started while the app was closed: the activity counts from the turn's own start, as the chat does,
    /// not from the moment the app found it.
    @Test func aTurnFoundRunningCountsFromTheGatewaysStartAndNotFromWhenTheAppFoundIt() async throws {
        let gateway = FakeGateway()
        let began = Date().addingTimeInterval(-90)
        gateway.update {
            $0.resumeRunning = true
            $0.resumeTurnStartedAt = began
            $0.activeSessions = [ActiveSession(runtimeID: "rt-stored1", storedID: "stored1", status: "working")]
        }
        let host = FakeActivityHost()
        let coordinator = make(gateway: gateway, host: host)
        coordinator.start()
        #expect(await eventually { host.activities.count == 1 })
        #expect(host.activities.first?.attributes.startedAt == began)
        await coordinator.stop()
    }

    @Test func thePushToStartTokenGoesToTheServerAndSwitchingActivitiesOffRemovesEverything() async throws {
        let gateway = FakeGateway()
        let host = FakeActivityHost()
        let service = FakePushService()
        let preferences = Preferences(defaults: TestDefaults.make())
        let registry = LiveActivityPushRegistry(
            service: service, deviceID: "device-1", sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        let coordinator = LiveActivityCoordinator(
            gateway: gateway, host: host, preferences: preferences, isActive: true, canStart: { true },
            backgroundTasks: FakeBackgroundTasks(),
            sleep: { duration in if duration != .seconds(8) { try await Task.sleep(for: duration) } },
            serverPush: registry, storedIDLookup: { $0 == "rt" ? "stored1" : nil },
            identity: { _, title in .init(title: title ?? "Chat", agentName: "Atlas", avatarFile: nil, profile: nil) }
        )
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers && registry.availability.isReady })
        host.emitPushToStartToken(Data([0xFA, 0xCE]))
        #expect(await eventually { service.calls.contains(.pushToStart("face")) })

        preferences.liveActivitiesEnabled = false
        #expect(await eventually { service.calls.contains(.removePushToStart) })
        await coordinator.stop()
    }
}
