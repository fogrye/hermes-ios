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
        if let payload, isInFront?(payload) == true { return [] }
        return [.banner, .list, .sound, .badge]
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

final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationCenterDelegate()

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let payload = NotificationPayload(userInfo: notification.request.content.userInfo)
        return await MainActor.run { NotificationRouter.shared.presentation(for: payload) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let payload = NotificationPayload(userInfo: response.notification.request.content.userInfo)
        let command = NotificationCommand(
            actionIdentifier: response.actionIdentifier, userText: (response as? UNTextInputNotificationResponse)?.userText
        )
        await NotificationRouter.shared.handle(command, payload: payload)
    }
}
