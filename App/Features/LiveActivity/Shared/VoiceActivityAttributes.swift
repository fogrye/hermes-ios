import ActivityKit
import Foundation

/// The Live Activity of a voice conversation. Compiled into the app and into the widget extension (`HermesWidgets`).
/// The timer counts from `startedAt` without updates from the app.
nonisolated struct VoiceActivityAttributes: ActivityAttributes {
    var title: String
    var agentName: String
    /// File name of the agent's avatar in the shared container (`LiveActivityShared.avatarDirectory`).
    var avatarFile: String?

    nonisolated struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case connecting, listening, thinking, speaking, waiting, paused
        }

        var phase: Phase
        var isMuted: Bool
        var startedAt: Date
    }
}
