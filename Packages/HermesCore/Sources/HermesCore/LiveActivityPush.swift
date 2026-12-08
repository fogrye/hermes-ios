import Foundation

/// How a server stands towards background Live Activity updates: the Hermes server plugin
/// (`fogrye/hermes-live-activity` (https://fj.kuvsh.pro/fogrye/hermes-live-activity)) sends them through APNs, so without it an activity only updates while the app runs.
public enum LiveActivityPushAvailability: Hashable, Sendable {
    /// Not asked yet (or the server could not be reached): nothing is claimed either way.
    case unknown
    /// The server has no such plugin (its route answers 404): the activity keeps its local-only behaviour.
    case unavailable
    /// The plugin is installed but cannot send yet (no APNs key, no HTTP/2 transport); `problems` say what to fix.
    case notReady(problems: [String])
    /// The server sends the pushes. `pushToStart`: it can also start an activity for a turn the app is not showing.
    case ready(pushToStart: Bool)

    public var isReady: Bool {
        if case .ready = self { true } else { false }
    }
}

/// `GET /api/plugins/hermes-live-activity/status`.
public struct LiveActivityPushStatus: Hashable, Sendable, Decodable {
    public var ready: Bool
    public var problems: [String]
    public var bundleID: String?
    public var pushToStart: Bool

    enum CodingKeys: String, CodingKey {
        case ready, problems
        case bundleID = "bundle_id"
        case pushToStart = "push_to_start"
    }

    public init(ready: Bool, problems: [String] = [], bundleID: String? = nil, pushToStart: Bool = false) {
        self.ready = ready
        self.problems = problems
        self.bundleID = bundleID
        self.pushToStart = pushToStart
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ready = try container.decode(Bool.self, forKey: .ready)
        problems = try container.decodeIfPresent([String].self, forKey: .problems) ?? []
        bundleID = try container.decodeIfPresent(String.self, forKey: .bundleID)
        pushToStart = try container.decodeIfPresent(Bool.self, forKey: .pushToStart) ?? false
    }

    public var availability: LiveActivityPushAvailability {
        ready ? .ready(pushToStart: pushToStart) : .notReady(problems: problems)
    }
}

/// Which APNs host the device token belongs to (a development-signed build talks to the sandbox).
public enum PushEnvironment: String, Hashable, Sendable, Codable {
    case sandbox, production
}

/// One Live Activity the server may push to: `POST /api/plugins/hermes-live-activity/activities`.
public struct LiveActivityRegistration: Hashable, Sendable, Encodable {
    /// What the app shows for the chat, which the server cannot know; it adds the turn's progress to it.
    public struct Identity: Hashable, Sendable, Encodable {
        public var chatTitle: String
        public var agentName: String
        public var avatarFile: String?
        public var chatID: String?
        public var profile: String?

        public init(chatTitle: String, agentName: String, avatarFile: String? = nil, chatID: String? = nil, profile: String? = nil) {
            self.chatTitle = chatTitle
            self.agentName = agentName
            self.avatarFile = avatarFile
            self.chatID = chatID
            self.profile = profile
        }
    }

    public var activityID: String
    public var deviceID: String
    /// The stored id of the chat: what the server's turn hooks call the session.
    public var sessionID: String
    public var profile: String
    /// The activity's push token, hex.
    public var pushToken: String
    public var environment: PushEnvironment
    public var bundleID: String
    /// "Show Tool Calls": off, the server words every tool step "Working".
    public var showTools: Bool
    public var base: Identity

    enum CodingKeys: String, CodingKey {
        case activityID = "activity_id"
        case deviceID = "device_id"
        case sessionID = "session_id"
        case profile
        case pushToken = "push_token"
        case environment
        case bundleID = "bundle_id"
        case showTools = "show_tools"
        case base
    }

    public init(
        activityID: String,
        deviceID: String,
        sessionID: String,
        profile: String,
        pushToken: String,
        environment: PushEnvironment,
        bundleID: String,
        showTools: Bool,
        base: Identity
    ) {
        self.activityID = activityID
        self.deviceID = deviceID
        self.sessionID = sessionID
        self.profile = profile
        self.pushToken = pushToken
        self.environment = environment
        self.bundleID = bundleID
        self.showTools = showTools
        self.base = base
    }
}

/// The server plugin's registration routes (`/api/plugins/hermes-live-activity/…`), reached with the account's own credential
/// like every side request. `nil`-returning probes and 404s never reach the user: a server without the plugin keeps working
/// as before.
public protocol LiveActivityPushServicing: Sendable {
    /// Feature detection. A 404 (no plugin) is `.unavailable`; a server that cannot be reached throws.
    func liveActivityPushAvailability() async throws -> LiveActivityPushAvailability
    /// Registers (or refreshes) the push token and identity of one activity.
    func registerLiveActivity(_ registration: LiveActivityRegistration) async throws
    /// The activity ended or Live Activities were switched off. Idempotent.
    func unregisterLiveActivity(id: String) async throws
    /// The device's push-to-start token (iOS 17.2+), which lets the server open an activity for a turn the app does not show.
    func registerPushToStart(deviceID: String, token: String, environment: PushEnvironment, bundleID: String) async throws
    func unregisterPushToStart(deviceID: String) async throws
    /// The app is open (`foreground: true`, renewed about every 20 s: the server stays quiet, the app updates the activity
    /// itself) or has left (the server takes over at once with the state it knows).
    func liveActivityPresence(deviceID: String, foreground: Bool, activityIDs: [String]) async throws
}
