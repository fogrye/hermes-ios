import ActivityKit
import Foundation

/// What the voice coordinator needs from ActivityKit; faked in tests.
@MainActor
protocol VoiceActivityHosting: AnyObject {
    /// The system setting "Live Activities" for this app is on.
    var isAllowed: Bool { get }
    /// Starts the activity; throws when the system refuses (disabled, too many, app not in front).
    func start(attributes: VoiceActivityAttributes, state: VoiceActivityAttributes.ContentState) throws -> String
    func update(id: String, state: VoiceActivityAttributes.ContentState) async
    /// Ends the activity and removes it from the Lock Screen at once.
    func end(id: String) async
}

/// ActivityKit for the voice activity. No push: the app's own updates are all there is (it keeps running while the
/// conversation does).
@MainActor
final class VoiceActivityKitHost: VoiceActivityHosting {
    init() {}

    var isAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func start(attributes: VoiceActivityAttributes, state: VoiceActivityAttributes.ContentState) throws -> String {
        let activity = try Activity<VoiceActivityAttributes>.request(
            attributes: attributes, content: ActivityContent(state: state, staleDate: nil), pushType: nil
        )
        return activity.id
    }

    func update(id: String, state: VoiceActivityAttributes.ContentState) async {
        await Self.update(id: id, content: ActivityContent(state: state, staleDate: nil))
    }

    func end(id: String) async {
        await Self.end(id: id)
    }

    // `Activity` is not `Sendable` and its async methods are `@concurrent`: each call looks the activity up by id itself.
    nonisolated private static func update(
        id: String, content: ActivityContent<VoiceActivityAttributes.ContentState>
    ) async {
        guard let activity = Activity<VoiceActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.update(content)
    }

    nonisolated private static func end(id: String) async {
        guard let activity = Activity<VoiceActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
    }
}
