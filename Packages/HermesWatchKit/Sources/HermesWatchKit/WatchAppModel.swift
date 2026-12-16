import Foundation
import HermesCore
import Observation

/// Everything the Watch screens read and do. Views only read these properties and call these methods.
///
/// CONTRACT shared by the Watch UI, the complications and the implementation: do not rename or remove these public
/// members or change their types. Implementation state may be added (other files, internal members).
@MainActor
@Observable
public final class WatchAppModel {
    public enum Connection: Hashable, Sendable {
        /// No account yet: "Looking for iPhone…".
        case lookingForPhone
        case signedIn
    }

    public internal(set) var connection: Connection = .lookingForPhone
    /// All agents, default agent first.
    public internal(set) var agents: [WatchAgent] = []
    /// Recent chats of every agent, newest first (at most 20).
    public internal(set) var recentChats: [WatchChat] = []
    public internal(set) var settings = WatchSettings()
    /// The voice conversation on screen, `nil` when none.
    public internal(set) var voice: WatchVoiceState?
    /// The approval sheet was closed without an answer (the request stays open); reset when a new approval arrives.
    public internal(set) var approvalDismissed = false
    /// Model ids Settings › Model offers.
    public internal(set) var models: [String] = []
    /// Voices Settings › Voice offers (System voice first).
    public internal(set) var voices: [WatchVoiceChoice] = [WatchVoiceChoice(identifier: nil, name: "System voice")]
    /// Crown volume while speaking, 0…1.
    public var volume: Double = 0.7 {
        didSet { live.run?.setOutputVolume(volume) }
    }
    /// A voice chat is on screen (from its start until it ends); views switch screens on this, not on `voice != nil`.
    public internal(set) var isInVoice = false
    /// Live waveform bar heights, 0…1 (always 14 bars).
    public internal(set) var waveform: [Double] = Array(repeating: 0.2, count: 14)

    /// Demo launches only: the instant every timer counts to (and "ago" is measured against) instead of the live clock, so
    /// screenshots never move. `nil` on a normal launch.
    public internal(set) var demoClock: Date?

    /// What the implementation keeps that no view reads: the account, the gateway, the caches and the running voice session.
    let live = WatchLiveState()

    public init() {}

    /// Screenshot fixtures: launched with `-WatchDemo <rawValue>`, the app shows that board's state with fixed data
    /// (agents Hermes, Ops, Researcher, Writer; Ops for new chats; the docker-prune conversation of the boards) and no
    /// network. Built by `WatchAppModel.demo(_:)`; the UI opens the matching sheet/push/scroll position itself.
    public enum DemoScreen: String, CaseIterable, Sendable {
        case home, agents, signIn, listening, thinking, speaking, muted, paused, offline
        case approval, approvalMore, approvalDetails, settings, settingsMore
    }

    /// The screen a demo launch shows, `nil` for a normal launch.
    public internal(set) var demoScreen: DemoScreen?

    /// The agent new chats start with (settings, else the hand-off's, else the default agent).
    public var newChatAgent: WatchAgent? {
        if let profile = settings.newChatProfile, let agent = agents.first(where: { $0.profile == profile }) { return agent }
        return agents.first
    }
}
