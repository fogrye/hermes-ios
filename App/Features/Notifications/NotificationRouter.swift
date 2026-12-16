import Foundation
import Observation
import UIKit
import UserNotifications

/// Where a notification's tap or button goes. The system calls the delegate on its own schedule, often before the app has
/// signed anyone in (a tap that launched the app, a button that launched it in the background), so the router is a process-wide
/// object the composition root and the shell hook into:
///
/// - a **tap** leaves a link (`hermes://chat`, `room`, `schedule`) that the signed-in shell opens as soon as it exists;
/// - an **answer** (Allow Once, Deny, a choice, a typed reply) is handed to `handleAnswer`, which restores the session and
///   answers through the gateway (`NotificationActionBridge`);
/// - a notification that arrives while the app is open is shown unless its chat is in front (`presentation`).
@MainActor
@Observable
final class NotificationRouter {
    static let shared = NotificationRouter()

    struct Link: Equatable {
        var url: URL
        /// The server the notification came from (`ServerCache.digest`).
        var server: String?
    }

    /// A tap that nobody has opened yet.
    private(set) var pending: Link?

    @ObservationIgnored var handleAnswer: (@MainActor (NotificationCommand, NotificationPayload) async -> Void)?
    /// Whether the chat the notification is about is in front of the user (the signed-in session's `OpenChatTracker`).
    @ObservationIgnored var isInFront: (@MainActor (NotificationPayload) -> Bool)?

    func handle(_ command: NotificationCommand, payload: NotificationPayload?) async {
        guard let payload else { return }
        switch command {
        case .dismiss:
            return
        case .open:
            guard let url = payload.url else { return }
            pending = Link(url: url, server: payload.server)
        case .allowOnce, .deny, .choice, .reply:
            await handleAnswer?(command, payload)
        }
    }

    /// The pending tap, taken once.
    func take() -> Link? {
        defer { pending = nil }
        return pending
    }

    /// How a notification that arrives while the app is open is shown: not at all for the chat the user is looking at.
    func presentation(for payload: NotificationPayload?) -> UNNotificationPresentationOptions {
        if let payload, !payload.isReposted, isInFront?(payload) == true {
            AppLog.notifications.notice("a \(payload.event?.rawValue ?? "?", privacy: .public) notification arrived for the chat in front: not shown")
            return []
        }
        AppLog.notifications.notice("a notification arrived while the app is open: shown")
        return [.banner, .list, .sound, .badge]
    }

    /// A request for the user's answer that arrived for the chat in front, so it was not shown. The user can leave a moment
    /// later (the push was on its way before the app told the server the chat was open, or before it was told the app left):
    /// when the app goes to the background, the ones still waiting are posted again (`takeHeld`).
    struct Held {
        let identifier: String
        let session: String
        let content: UNNotificationContent
        let at: Date
    }

    @ObservationIgnored private var held: [String: Held] = [:]
    /// A held request is not worth posting after this long (the plugin's own expiry for an approval is ten minutes too).
    nonisolated static let holdLimit: TimeInterval = 600

    /// What the delegate does with a notification that arrives while the app is open: `presentation`, and a swallowed
    /// approval or question of a chat is kept for the moment the app leaves.
    func present(_ request: UNNotificationRequest, now: Date = Date()) -> UNNotificationPresentationOptions {
        let payload = NotificationPayload(userInfo: request.content.userInfo)
        let options = presentation(for: payload)
        if options.isEmpty, payload?.event == .needsInput, let session = payload?.session {
            held[request.identifier] = Held(identifier: request.identifier, session: session, content: request.content, at: now)
        }
        return options
    }

    /// The held requests, once (the app is leaving): none older than `holdLimit`.
    func takeHeld(now: Date = Date()) -> [Held] {
        defer { held = [:] }
        return held.values.filter { now.timeIntervalSince($0.at) < Self.holdLimit }.sorted { $0.at < $1.at }
    }
}

/// The links notifications open besides `hermes://chat` (`LiveActivityShared.parseChatURL`).
enum NotificationLink: Equatable {
    case room(id: String)
    case schedule(job: String)

    static func parse(_ url: URL) -> Self? {
        guard url.scheme == LiveActivityShared.urlScheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? {
            components.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        switch url.host {
        case "room": return value("id").map(Self.room)
        case "schedule": return value("job").map(Self.schedule)
        default: return nil
        }
    }
}

/// The APNs device token, as the system hands it to the app delegate (possibly before any session exists).
@MainActor
final class NotificationTokenHub {
    static let shared = NotificationTokenHub()

    private(set) var token: String?
    /// The signed-in session's registry.
    var onToken: (@MainActor (String) -> Void)?

    func received(_ data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        token = hex
        onToken?(hex)
    }

    func received(hex: String) {
        token = hex.lowercased()
        onToken?(hex.lowercased())
    }
}

final class HermesAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        guard !LaunchOptions.current.isHostingUnitTests else { return true }
        #if DEBUG
        StallMeter.startIfRequested()
        #endif
        // Before the first scene connects: MetricKit hands over the payloads of earlier runs to whoever subscribed by then.
        MetricKitReporter.shared.start()
        let center = UNUserNotificationCenter.current()
        center.delegate = NotificationCenterDelegate.shared
        // Registered at every launch: a notification that arrives while the app is not running uses the categories registered last.
        center.setNotificationCategories(NotificationCategories.all)
        if let hex = LaunchOptions.current.pushToken { NotificationTokenHub.shared.received(hex: hex) }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        NotificationTokenHub.shared.received(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        AppLog.notifications.error("remote notification registration failed: \(String(describing: error), privacy: .private)")
    }
}

/// The system's callbacks run on the main actor on purpose: the completion handler the async methods end with is called by
/// the thread the method finished on, and UIKit's own bookkeeping after a notification action (the state-restoration
/// snapshot) asserts the main thread (`_performBlockAfterCATransactionCommitSynchronizes` aborted the app the first time a
/// button was pressed on a notification while the app was away).
@MainActor
final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationCenterDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        NotificationRouter.shared.present(notification.request)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let payload = NotificationPayload(userInfo: response.notification.request.content.userInfo)
        let command = NotificationCommand(
            actionIdentifier: response.actionIdentifier, userText: (response as? UNTextInputNotificationResponse)?.userText
        )
        await NotificationRouter.shared.handle(command, payload: payload)
    }
}
