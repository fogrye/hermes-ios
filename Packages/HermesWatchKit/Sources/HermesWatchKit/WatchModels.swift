import Foundation
import HermesCore

// The values the Watch screens and complications draw. Plain data: `WatchAppModel` produces them, the views only read.

/// An agent's look, as Desktop stores it (`ui_meta["hermes-bots"]`) plus a small photo thumbnail.
public struct AgentLook: Hashable, Sendable, Codable {
    /// The profile name: seeds the default colour and shape.
    public var seed: String
    /// The title the initials come from.
    public var name: String
    /// The stored shape string (`circle`, `squircle`, `blobatar:…`); `nil` = Desktop's default for `seed`.
    public var shapeWire: String?
    /// `#RRGGBB`; `nil` = Desktop's default for `seed`.
    public var colorHex: String?
    public var emoji: String?
    /// Hermes itself, uncustomised: draws the Hermes mark.
    public var isHermes: Bool
    /// A downsampled square photo (at most 96 px), drawn instead of the shape.
    public var photo: Data?

    public init(
        seed: String,
        name: String,
        shapeWire: String? = nil,
        colorHex: String? = nil,
        emoji: String? = nil,
        isHermes: Bool = false,
        photo: Data? = nil
    ) {
        self.seed = seed
        self.name = name
        self.shapeWire = shapeWire
        self.colorHex = colorHex
        self.emoji = emoji
        self.isHermes = isHermes
        self.photo = photo
    }
}

/// One agent (a Hermes profile, from `profiles.list`).
public struct WatchAgent: Identifiable, Hashable, Sendable, Codable {
    public var profile: String
    public var title: String
    /// The agent's default model id, for Settings.
    public var model: String?
    public var look: AgentLook

    public var id: String { profile }

    public init(profile: String, title: String, model: String? = nil, look: AgentLook) {
        self.profile = profile
        self.title = title
        self.model = model
        self.look = look
    }
}

/// A recent chat on Home (any agent).
public struct WatchChat: Identifiable, Hashable, Sendable {
    public var key: SessionKey
    public var title: String
    public var agent: WatchAgent
    public var lastActive: Date?
    /// An approval or a question waits: yellow dot on the avatar, "Waiting for you" in yellow.
    public var waitingForYou: Bool

    public var id: SessionKey { key }

    public init(key: SessionKey, title: String, agent: WatchAgent, lastActive: Date?, waitingForYou: Bool) {
        self.key = key
        self.title = title
        self.agent = agent
        self.lastActive = lastActive
        self.waitingForYou = waitingForYou
    }
}

/// The voice screen's state line (and what the bottom bar offers).
public enum WatchVoicePhase: Hashable, Sendable {
    case connecting
    case listening
    /// `tool`: the running tool ("Running `terminal`"), `nil` while the model thinks.
    case thinking(tool: String?)
    case speaking
    case muted
    case paused
    case offline
}

/// An approval the agent waits for, as the Watch shows it.
public struct WatchApproval: Identifiable, Hashable, Sendable {
    public var id: String
    public var agent: WatchAgent
    public var key: SessionKey?
    public var tool: String
    public var command: String
    /// Why it was flagged; `nil` when the server gave no reason.
    public var reason: String?

    public init(id: String, agent: WatchAgent, key: SessionKey?, tool: String, command: String, reason: String?) {
        self.id = id
        self.agent = agent
        self.key = key
        self.tool = tool
        self.command = command
        self.reason = reason
    }
}

/// The voice conversation screen.
public struct WatchVoiceState: Hashable, Sendable {
    public enum CaptionTone: Hashable, Sendable { case primary, secondary, tertiary }

    public var agent: WatchAgent
    public var key: SessionKey?
    /// The call time counts from here.
    public var startedAt: Date
    public var phase: WatchVoicePhase
    public var caption: String
    public var captionTone: CaptionTone
    /// Speech was heard in the open utterance: "Send now" is enabled.
    public var canSendNow: Bool
    /// The approval waiting; the approval sheet shows while it is set and not dismissed.
    public var approval: WatchApproval?

    public init(
        agent: WatchAgent,
        key: SessionKey?,
        startedAt: Date,
        phase: WatchVoicePhase,
        caption: String,
        captionTone: CaptionTone,
        canSendNow: Bool,
        approval: WatchApproval?
    ) {
        self.agent = agent
        self.key = key
        self.startedAt = startedAt
        self.phase = phase
        self.caption = caption
        self.captionTone = captionTone
        self.canSendNow = canSendNow
        self.approval = approval
    }
}

public enum WatchSpokenReplies: String, Hashable, Sendable, Codable, CaseIterable { case thisWatch, off }

public enum WatchSpeakingSpeed: String, Hashable, Sendable, Codable, CaseIterable { case slower, normal, faster }

/// A voice the Watch can speak with; `identifier == nil` is "System voice".
public struct WatchVoiceChoice: Identifiable, Hashable, Sendable {
    public var identifier: String?
    public var name: String
    public var id: String { identifier ?? "system" }

    /// The platform's own voice, first in the list.
    public static var system: Self { Self(identifier: nil, name: String(localized: "System voice", bundle: .module)) }

    public init(identifier: String?, name: String) {
        self.identifier = identifier
        self.name = name
    }
}

/// The Watch's own settings (persisted on the Watch).
public struct WatchSettings: Hashable, Sendable, Codable {
    public var newChatProfile: String?
    /// `nil` = the agent's default model.
    public var newChatModel: String?
    public var spokenReplies: WatchSpokenReplies
    /// `nil` = System voice.
    public var voiceIdentifier: String?
    public var speakingSpeed: WatchSpeakingSpeed
    public var approveByVoice: Bool

    public init(
        newChatProfile: String? = nil,
        newChatModel: String? = nil,
        spokenReplies: WatchSpokenReplies = .thisWatch,
        voiceIdentifier: String? = nil,
        speakingSpeed: WatchSpeakingSpeed = .normal,
        approveByVoice: Bool = true
    ) {
        self.newChatProfile = newChatProfile
        self.newChatModel = newChatModel
        self.spokenReplies = spokenReplies
        self.voiceIdentifier = voiceIdentifier
        self.speakingSpeed = speakingSpeed
        self.approveByVoice = approveByVoice
    }
}

/// The agents the complications offer, shared with the widget extension through the Watch's App Group.
public enum WatchAgentShelf {
    public static let appGroup = "group.xyz.kuvshynov.hermes.watch"
    static let key = "watch.agents"
    /// The `kind` of the complication that offers these agents.
    public static let widgetKind = "TalkToAgentWidget"

    public static func save(_ agents: [WatchAgent]) {
        guard let defaults = UserDefaults(suiteName: appGroup), let data = try? JSONEncoder().encode(agents) else { return }
        defaults.set(data, forKey: key)
    }

    public static func load() -> [WatchAgent] {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: key),
              let agents = try? JSONDecoder().decode([WatchAgent].self, from: data)
        else { return [] }
        return agents
    }
}

/// `hermes://voice?profile=<name>`: what a complication opens on the Watch.
public enum WatchVoiceLink {
    public static func url(profile: String?) -> URL {
        var components = URLComponents()
        components.scheme = "hermes"
        components.host = "voice"
        if let profile { components.queryItems = [URLQueryItem(name: "profile", value: profile)] }
        return components.url ?? URL(fileURLWithPath: "/")
    }

    /// `.some(nil)` = the agent for new chats; `nil` = not a voice link.
    public static func profile(in url: URL) -> String?? {
        guard url.scheme == "hermes", url.host == "voice" else { return nil }
        let profile = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "profile" }?.value
        return .some(profile.flatMap { $0.isEmpty ? nil : $0 })
    }
}
