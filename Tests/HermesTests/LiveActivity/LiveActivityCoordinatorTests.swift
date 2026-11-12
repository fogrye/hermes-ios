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
    private var counter = 0

    func start(attributes: TurnActivityAttributes, state: TurnActivityAttributes.ContentState, staleDate: Date) throws -> String {
        counter += 1
        let id = "activity-\(counter)"
        activities.append(HostedActivity(id: id, attributes: attributes, state: state, isActive: true))
        return id
    }

    func update(id: String, state: TurnActivityAttributes.ContentState, staleDate: Date?, alert: ActivityAlert?) async {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities[index].state = state
    }

    func end(id: String, state: TurnActivityAttributes.ContentState, dismissAt: Date?) async {
        ended.append((id, state, dismissAt))
        activities.removeAll { $0.id == id }
    }
}

@MainActor
private final class FakeBackgroundTasks: BackgroundTasking {
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        UIBackgroundTaskIdentifier(rawValue: 1)
    }

    func end(_ task: UIBackgroundTaskIdentifier) {}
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

        #expect(await eventually { host.activities.isEmpty })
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
}
