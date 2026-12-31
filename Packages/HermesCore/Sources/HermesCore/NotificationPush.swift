import Foundation

/// The four things the server may notify about; each has its own switch in Settings and in the server's registration.
public struct NotificationEventPreferences: Hashable, Sendable, Codable {
    /// An agent waits for an approval or a question.
    public var needsInput: Bool
    /// A reply finished while the user is away from that chat.
    public var finished: Bool
    /// A message from another device, or from a bot in a group chat.
    public var otherClient: Bool
    /// A scheduled job finished or failed.
    public var schedule: Bool

    public init(needsInput: Bool = true, finished: Bool = true, otherClient: Bool = true, schedule: Bool = true) {
        self.needsInput = needsInput
        self.finished = finished
        self.otherClient = otherClient
        self.schedule = schedule
    }

    enum CodingKeys: String, CodingKey {
        case needsInput = "needs_input"
        case finished
        case otherClient = "other_client"
        case schedule
    }

    /// Nothing is notified: the device has no reason to keep a registration.
    public var isAllOff: Bool { !(needsInput || finished || otherClient || schedule) }
}

/// How a server stands towards notifications: the Hermes server plugin (`fogrye/hermes-live-activity` (https://fj.kuvsh.pro/fogrye/hermes-live-activity)) sends them
/// through APNs when its status route says so.
public enum NotificationAvailability: Hashable, Sendable {
    /// Not asked yet (or the server could not be reached): nothing is claimed either way.
    case unknown
    /// No plugin (its route answers 404), or one that is too old to send notifications.
    case unavailable
    /// The plugin is installed but cannot send yet (no APNs key or relay); `problems` say what to fix.
    case notReady(problems: [String])
    case ready

    public var isReady: Bool {
        if case .ready = self { true } else { false }
    }

    /// What is kept between launches, so Settings draws the right words on its first frame.
    public var cacheValue: String {
        switch self {
        case .unknown: "unknown"
        case .unavailable: "unavailable"
        case .notReady: "notReady"
        case .ready: "ready"
        }
    }

    public init(cacheValue: String?) {
        switch cacheValue {
        case "unavailable": self = .unavailable
        case "notReady": self = .notReady(problems: [])
        case "ready": self = .ready
        default: self = .unknown
        }
    }
}

/// `GET /api/plugins/hermes-live-activity/status`, the part notifications read.
public struct NotificationPushStatus: Hashable, Sendable, Decodable {
    public var ready: Bool
    public var problems: [String]
    /// The plugin sends notifications (a version without the field only updates Live Activities).
    public var notifications: Bool

    public init(ready: Bool, problems: [String] = [], notifications: Bool = false) {
        self.ready = ready
        self.problems = problems
        self.notifications = notifications
    }

    enum CodingKeys: String, CodingKey {
        case ready, problems, notifications
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ready = try container.decode(Bool.self, forKey: .ready)
        problems = try container.decodeIfPresent([String].self, forKey: .problems) ?? []
        notifications = try container.decodeIfPresent(Bool.self, forKey: .notifications) ?? false
    }

    public var availability: NotificationAvailability {
        guard notifications else { return .unavailable }
        return ready ? .ready : .notReady(problems: problems)
    }
}

/// This device's notification token and switches: `PUT /api/plugins/hermes-live-activity/devices/{id}/notifications`.
public struct NotificationRegistration: Hashable, Sendable {
    /// The APNs device token, lowercase hex.
    public var token: String
    public var environment: PushEnvironment
    public var bundleID: String
    /// The agents notifications are wanted for; empty: every agent.
    public var profiles: [String]
    public var prefs: NotificationEventPreferences
    /// A digest of the server's address: echoed in every push so a tap on another server's notification is not opened here.
    public var server: String

    public init(
        token: String,
        environment: PushEnvironment,
        bundleID: String,
        profiles: [String] = [],
        prefs: NotificationEventPreferences = .init(),
        server: String
    ) {
        self.token = token
        self.environment = environment
        self.bundleID = bundleID
        self.profiles = profiles
        self.prefs = prefs
        self.server = server
    }
}

/// The server plugin's notification routes, reached with the account's own credential like every side request.
public protocol NotificationPushServicing: Sendable {
    /// Feature detection. A 404 (no plugin) is `.unavailable`; a server that cannot be reached throws.
    func notificationAvailability() async throws -> NotificationAvailability
    /// Registers (or refreshes) the device's token and switches.
    func registerNotifications(deviceID: String, _ registration: NotificationRegistration) async throws
    /// Sign-out, a server switch or every switch off. Idempotent.
    func unregisterNotifications(deviceID: String) async throws
    /// The app is open (`foreground: true`, renewed about every 20 s) with these chats in front of the user, or has left.
    func notificationPresence(deviceID: String, foreground: Bool, openSessions: [String]) async throws
    /// The chats this device started or wrote into (stored session ids), and in `sent` one entry, in order, for every message
    /// that leaves this phone now; at most `OwnSessions.batchLimit` of each per call. A plugin that reads `sent` tells this
    /// device only of the turns its messages started (also while `sent` is empty); one that does not goes by the chats
    /// (the registration says `scope: own`). `sessionIDs` never counts as a send. `false`: the plugin does not take reports
    /// (an older plugin answers 404, a profile that does not run it 403), which is no error: nothing is retried.
    func reportOwnSessions(deviceID: String, sessionIDs: [String], sent: [String]) async throws -> Bool
}

public enum OwnSessions {
    /// The most ids each list of one report carries (the plugin refuses more).
    public static let batchLimit = 100
}
