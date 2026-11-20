import UIKit
import UserNotifications

/// Where the user stands with the system's permission for notifications.
enum NotificationPermission: String, Sendable {
    /// Not asked yet: the system prompt has not been shown.
    case notDetermined
    case denied
    /// Allowed (also provisional and ephemeral): notifications are shown.
    case allowed
}

/// The slice of the system the notification code uses, so tests can stand in for it.
@MainActor
protocol NotificationCentering: AnyObject {
    func permission() async -> NotificationPermission
    /// Shows the system prompt (once in the life of the install); whether the user allowed notifications.
    func requestPermission() async -> Bool
    func registerForRemoteNotifications()
    /// Removes what the notification center still shows for one chat (thread id).
    func removeDelivered(threadID: String) async
    func removeAllDelivered()
    /// The app icon's badge.
    func setBadge(_ count: Int)
    /// A notification the app posts itself (an answer that has to be given in the app).
    func postLocal(title: String, body: String, userInfo: [String: Any], threadID: String?)
    /// Posts a notification that arrived while its chat was in front again (the user left before seeing it).
    func repost(_ content: UNNotificationContent, identifier: String)
}

@MainActor
final class SystemNotificationCenter: NotificationCentering {
    static let shared = SystemNotificationCenter()

    private var center: UNUserNotificationCenter { .current() }

    func permission() async -> NotificationPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func registerForRemoteNotifications() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    func removeDelivered(threadID: String) async {
        let ids = await center.deliveredNotifications()
            .filter { $0.request.content.threadIdentifier == threadID }
            .map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func removeAllDelivered() {
        center.removeAllDeliveredNotifications()
    }

    func setBadge(_ count: Int) {
        center.setBadgeCount(count) { _ in }
    }

    func postLocal(title: String, body: String, userInfo: [String: Any], threadID: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        if let threadID { content.threadIdentifier = threadID }
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { _ in }
    }

    func repost(_ content: UNNotificationContent, identifier: String) {
        guard let marked = content.mutableCopy() as? UNMutableNotificationContent else { return }
        marked.userInfo[NotificationPayload.repostedKey] = true
        center.add(UNNotificationRequest(identifier: identifier, content: marked, trigger: nil)) { _ in }
    }
}
