import ActivityKit
import Foundation

/// A Live Activity as the coordinator sees it. Value type: `Activity` itself is not `Sendable`.
nonisolated struct HostedActivity: Equatable, Identifiable {
    var id: String
    var attributes: TurnActivityAttributes
    var state: TurnActivityAttributes.ContentState
    /// Not ended yet (also when stale).
    var isActive: Bool
}

/// What the coordinator needs from ActivityKit; faked in tests.
@MainActor
protocol ActivityHosting: AnyObject {
    /// The system setting "Live Activities" for this app is on.
    var areActivitiesEnabled: Bool { get }
    /// Activities of this app that still show (left over from a previous process included).
    var activities: [HostedActivity] { get }
    /// Starts an activity; throws when the system refuses (disabled, too many, app not in front).
    func start(attributes: TurnActivityAttributes, state: TurnActivityAttributes.ContentState, staleDate: Date) throws -> String
    func update(id: String, state: TurnActivityAttributes.ContentState, staleDate: Date?, alert: ActivityAlert?) async
    /// Ends the activity showing `state`; it stays on the Lock Screen until `dismissAt` (`nil`: removed at once).
    func end(id: String, state: TurnActivityAttributes.ContentState, dismissAt: Date?) async
    /// The activity's APNs push token, the current one first and each rotation after it. Finishes when the activity does.
    func pushTokens(of id: String) -> AsyncStream<Data>
    /// The device's push-to-start token (the system rotates it), which lets a server open an activity of this type.
    func pushToStartTokens() -> AsyncStream<Data>
    /// The id of every activity that appears while the process runs: also one a push started while the app was suspended.
    func activityAppearances() -> AsyncStream<String>
}

extension ActivityHosting {
    func pushTokens(of id: String) -> AsyncStream<Data> { AsyncStream { $0.finish() } }
    func pushToStartTokens() -> AsyncStream<Data> { AsyncStream { $0.finish() } }
    func activityAppearances() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

/// An alert that wakes the screen / expands the Dynamic Island for a state that needs the user.
nonisolated struct ActivityAlert: Equatable {
    var title: String
    var body: String
}

/// ActivityKit. Activities are requested with `pushType: .token`: the server plugin (when the server has it) updates them
/// through APNs while the app is suspended; without one the app's own updates are all there is.
@MainActor
final class ActivityKitHost: ActivityHosting {
    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    var activities: [HostedActivity] {
        Activity<TurnActivityAttributes>.activities.map {
            HostedActivity(
                id: $0.id, attributes: $0.attributes, state: $0.content.state,
                // A stale one was not ended: it only went too long without an update.
                isActive: $0.activityState == .active || $0.activityState == .stale
            )
        }
    }

    func start(attributes: TurnActivityAttributes, state: TurnActivityAttributes.ContentState, staleDate: Date) throws -> String {
        let content = ActivityContent(state: state, staleDate: staleDate, relevanceScore: Self.relevance(of: state))
        let activity = try Activity<TurnActivityAttributes>.request(attributes: attributes, content: content, pushType: .token)
        return activity.id
    }

    func pushTokens(of id: String) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let task = Task { await Self.forwardPushTokens(of: id, to: continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func pushToStartTokens() -> AsyncStream<Data> {
        AsyncStream { continuation in
            let task = Task {
                for await token in Activity<TurnActivityAttributes>.pushToStartTokenUpdates { continuation.yield(token) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func activityAppearances() -> AsyncStream<String> {
        AsyncStream { continuation in
            let task = Task {
                for await activity in Activity<TurnActivityAttributes>.activityUpdates { continuation.yield(activity.id) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // `Activity` is not `Sendable`: the lookup by id happens inside the task that follows its tokens.
    nonisolated private static func forwardPushTokens(of id: String, to continuation: AsyncStream<Data>.Continuation) async {
        guard let activity = Activity<TurnActivityAttributes>.activities.first(where: { $0.id == id }) else {
            continuation.finish()
            return
        }
        for await token in activity.pushTokenUpdates { continuation.yield(token) }
        continuation.finish()
    }

    func update(id: String, state: TurnActivityAttributes.ContentState, staleDate: Date?, alert: ActivityAlert?) async {
        let content = ActivityContent(state: state, staleDate: staleDate, relevanceScore: Self.relevance(of: state))
        await Self.update(id: id, content: content, alert: alert)
    }

    func end(id: String, state: TurnActivityAttributes.ContentState, dismissAt: Date?) async {
        let content = ActivityContent(state: state, staleDate: nil)
        await Self.end(id: id, content: content, dismissAt: dismissAt)
    }

    // `Activity` is not `Sendable` and its async methods are `@concurrent`: each call looks the activity up by id itself.
    nonisolated private static func update(
        id: String, content: ActivityContent<TurnActivityAttributes.ContentState>, alert: ActivityAlert?
    ) async {
        guard let activity = Activity<TurnActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        if let alert {
            let configuration = AlertConfiguration(
                title: LocalizedStringResource(stringLiteral: alert.title),
                body: LocalizedStringResource(stringLiteral: alert.body),
                sound: .default
            )
            await activity.update(content, alertConfiguration: configuration)
        } else {
            await activity.update(content)
        }
    }

    nonisolated private static func end(
        id: String, content: ActivityContent<TurnActivityAttributes.ContentState>, dismissAt: Date?
    ) async {
        guard let activity = Activity<TurnActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.end(content, dismissalPolicy: dismissAt.map { .after($0) } ?? .immediate)
    }

    /// An activity that waits for the user outranks one that works, which outranks one that is done.
    private static func relevance(of state: TurnActivityAttributes.ContentState) -> Double {
        if state.phase.needsInput { return 100 }
        return state.phase.isFinished ? 10 : 50
    }
}
