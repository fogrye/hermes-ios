import Foundation
import HermesCore
import Testing
import UIKit
@testable import Hermes

@MainActor
private final class AlertHost: ActivityHosting {
    var areActivitiesEnabled = true
    private(set) var activities: [HostedActivity] = []
    private(set) var alerts: [ActivityAlert] = []

    func start(attributes: TurnActivityAttributes, state: TurnActivityAttributes.ContentState, staleDate: Date) throws -> String {
        activities.append(HostedActivity(id: "a1", attributes: attributes, state: state, isActive: true))
        return "a1"
    }

    func update(id: String, state: TurnActivityAttributes.ContentState, staleDate: Date?, alert: ActivityAlert?) async {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities[index].state = state
        if let alert { alerts.append(alert) }
    }

    func end(id: String, state: TurnActivityAttributes.ContentState, dismissAt: Date?) async { activities = [] }
    func pushTokens(of id: String) -> AsyncStream<Data> { AsyncStream { _ in } }
    func pushToStartTokens() -> AsyncStream<Data> { AsyncStream { _ in } }
    func activityAppearances() -> AsyncStream<String> { AsyncStream { _ in } }
}

@MainActor
private final class NoBackgroundTime: BackgroundTasking {
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        UIBackgroundTaskIdentifier(rawValue: 1)
    }
    func end(_ task: UIBackgroundTaskIdentifier) {}
}

/// One alert per approval or question. With this phone registered for notifications the server's notification is it and the
/// activity changes silently; otherwise the app may alert on the activity, once, for a turn this phone started.
@MainActor
@Suite("Live Activity alerts")
struct LiveActivityAlertTests {
    struct Case: CustomTestStringConvertible {
        var registered = false
        var switchOn = true
        /// The app has just left; else it is in front.
        var away = true
        var chatInFront = false
        var phoneStarted = true
        var alerts: Int

        var testDescription: String {
            "registered \(registered), needs_input \(switchOn), away \(away), in front \(chatInFront), phone's \(phoneStarted)"
        }
    }

    nonisolated static let cases = [
        Case(alerts: 1),
        Case(switchOn: false, alerts: 0),
        Case(registered: true, alerts: 0),
        Case(registered: true, switchOn: false, alerts: 0),
        Case(away: false, alerts: 1),
        Case(away: false, chatInFront: true, alerts: 0),
        Case(registered: true, away: false, alerts: 0),
        Case(phoneStarted: false, alerts: 0),
        Case(registered: true, phoneStarted: false, alerts: 0),
    ]

    @Test(arguments: cases)
    func approval(_ scenario: Case) async {
        let gateway = FakeGateway()
        let host = AlertHost()
        let preferences = Preferences(defaults: TestDefaults.make())
        preferences.notifyNeedsInput = scenario.switchOn
        let coordinator = LiveActivityCoordinator(
            gateway: gateway, host: host, preferences: preferences, isActive: true, canStart: { true },
            backgroundTasks: NoBackgroundTime(),
            sleep: { duration in if duration != .seconds(8) { try await Task.sleep(for: duration) } },
            storedIDLookup: { $0 == "rt" ? "stored1" : nil },
            identity: { _, _ in .init(title: "Chat", agentName: "Hermes", avatarFile: nil, profile: nil) }
        )
        coordinator.serverAlerts = { scenario.registered }
        coordinator.chatsInFront = { scenario.chatInFront ? ["stored1"] : [] }
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers })
        if scenario.phoneStarted { coordinator.messageSent(storedID: "stored1") }
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        if scenario.away { coordinator.scenePhaseChanged(isActive: false) }

        coordinator.requestsReplaced(runtimeID: "rt", storedID: "stored1", with: [.approval(Fixture.approval(session: "rt"))])
        #expect(await eventually { host.activities.first?.state.phase == .approval })
        // The same request listed again (a reconnect) is not a second event.
        coordinator.requestsReplaced(runtimeID: "rt", storedID: "stored1", with: [.approval(Fixture.approval(session: "rt"))])
        try? await Task.sleep(for: .milliseconds(100))
        #expect(host.alerts.count == scenario.alerts)
        await coordinator.stop()
    }

    /// The next turn of a chat is this phone's only when the phone sent into it again.
    @Test func aLaterDesktopTurnIsSilent() async {
        let gateway = FakeGateway()
        let host = AlertHost()
        let coordinator = LiveActivityCoordinator(
            gateway: gateway, host: host, preferences: Preferences(defaults: TestDefaults.make()), isActive: true,
            canStart: { true }, backgroundTasks: NoBackgroundTime(),
            sleep: { duration in if duration != .seconds(8) { try await Task.sleep(for: duration) } },
            storedIDLookup: { $0 == "rt" ? "stored1" : nil },
            identity: { _, _ in .init(title: "Chat", agentName: "Hermes", avatarFile: nil, profile: nil) }
        )
        coordinator.start()
        #expect(await eventually { gateway.hasEventSubscribers })
        coordinator.messageSent(storedID: "stored1")
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t1")))
        #expect(await eventually { host.activities.count == 1 })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageComplete(MessageCompletion(text: "ok", status: .complete))))
        #expect(await eventually { host.activities.isEmpty })
        gateway.emit(GatewayEvent(sessionID: "rt", seq: nil, kind: .messageStart(turnID: "t2")))
        #expect(await eventually { host.activities.count == 1 })
        coordinator.requestsReplaced(runtimeID: "rt", storedID: "stored1", with: [.approval(Fixture.approval(session: "rt"))])
        #expect(await eventually { host.activities.first?.state.phase == .approval })
        #expect(host.alerts.isEmpty)
        await coordinator.stop()
    }
}
