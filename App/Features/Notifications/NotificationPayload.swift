import Foundation
import UserNotifications

/// What a push from the server's plugin carries for the app: the `hermes` dictionary next to `aps`
/// (`server-plugin/hermes-live-activity/hermes_la/notify.py`, `build_payload`).
nonisolated struct NotificationPayload: Equatable, Sendable {
    enum Event: String, Sendable {
        case needsInput = "needs_input"
        case finished
        case otherClient = "other_client"
        case schedule
    }

    var event: Event?
    /// The chat (a stored session id) or group chat the notification is about; `nil` for a scheduled job.
    var session: String?
    var profile: String?
    /// A digest of the server that sent it (`ServerCache.digest`); a tap on another server's notification is not opened here.
    var server: String?
    var url: URL?
    /// `approval`, `clarify`, `sudo`, `elicitation` (an MCP server's form) or `connection` (enable / install / authorize
    /// an MCP server or plugin) for a request that waits for the user. The last three only open the chat.
    var kind: String?
    /// The server plugin's own id of the request (not the gateway's).
    var requestID: String?
    var choices: [String] = []
    var room: String?
    var job: String?
    /// Posted again by the app itself when it left (`NotificationRouter.takeHeld`): shown even if the app still counts as open.
    var isReposted = false

    /// Marks a content the app posts again (`userInfo`, next to the server's own `hermes` dictionary).
    static let repostedKey = "hermes_reposted"

    /// `nil` for a notification that is not from the plugin.
    init?(userInfo: [AnyHashable: Any]) {
        guard let body = userInfo["hermes"] as? [String: Any] else { return nil }
        event = (body["event"] as? String).flatMap(Event.init(rawValue:))
        session = Self.text(body["session"])
        profile = Self.text(body["profile"])
        server = Self.text(body["server"])
        url = Self.text(body["url"]).flatMap(URL.init(string:))
        kind = Self.text(body["kind"])
        requestID = Self.text(body["request"])
        choices = (body["choices"] as? [Any])?.compactMap { $0 as? String } ?? []
        room = Self.text(body["room"])
        job = Self.text(body["job"])
        isReposted = userInfo[Self.repostedKey] as? Bool == true
    }

    init(event: Event? = nil, session: String? = nil, profile: String? = nil, server: String? = nil, url: URL? = nil, kind: String? = nil) {
        self.event = event
        self.session = session
        self.profile = profile
        self.server = server
        self.url = url
        self.kind = kind
    }

    private static func text(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The thread a notification groups under: its chat, group chat or job.
    var threadID: String? { session ?? room }
}

/// What the user did with a notification.
nonisolated enum NotificationCommand: Equatable, Sendable {
    /// A tap: open the chat, group chat or job.
    case open
    case allowOnce
    case deny
    /// A quick choice of a question: the index of the button (the answer's text is read from the open request).
    case choice(Int)
    case reply(String)
    case dismiss

    init(actionIdentifier: String, userText: String?) {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier: self = .open
        case UNNotificationDismissActionIdentifier: self = .dismiss
        case NotificationActionID.allowOnce: self = .allowOnce
        case NotificationActionID.deny: self = .deny
        case NotificationActionID.reply:
            let text = userText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self = text.isEmpty ? .open : .reply(text)
        default:
            self = NotificationActionID.choiceIndex(actionIdentifier).map(Self.choice) ?? .open
        }
    }

    /// An answer given without opening the app (the rest only open it).
    var answersInBackground: Bool {
        switch self {
        case .allowOnce, .deny, .choice, .reply: true
        case .open, .dismiss: false
        }
    }
}
