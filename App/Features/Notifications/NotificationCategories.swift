import Foundation
import UserNotifications

/// The identifiers of the categories a push names in `aps.category` and of the actions registered for them. The server's
/// `notify.py` and `tests/fixtures/notification-categories.json` carry the same list (`NotificationCategoryTests`).
nonisolated enum NotificationCategory {
    /// An approval: Allow once / Deny.
    static let approval = "hermes.approval"
    /// A question without quick choices: a text reply.
    static let clarifyText = "hermes.clarify.text"
    /// A password prompt, a connection card (enable an MCP server …) or a question with several parts: Open shows the chat.
    static let input = "hermes.input"
    static let finished = "hermes.finished"
    static let message = "hermes.message"
    static let room = "hermes.room"
    static let schedule = "hermes.schedule"

    /// The most choices a notification offers as buttons (iOS shows four actions).
    static let maxChoices = 4

    /// A question with two to four quick choices.
    static func clarifyChoices(_ count: Int) -> String { "hermes.clarify.choices.\(count)" }
}

nonisolated enum NotificationActionID {
    static let allowOnce = "allow_once"
    static let deny = "deny"
    static let reply = "reply"
    static let open = "open"

    static func choice(_ index: Int) -> String { "choice.\(index)" }

    static func choiceIndex(_ identifier: String) -> Int? {
        identifier.hasPrefix("choice.") ? Int(identifier.dropFirst("choice.".count)) : nil
    }
}

/// The categories registered with the system at every launch (a notification that arrives while the app is not running
/// is shown with the categories registered last).
enum NotificationCategories {
    static var all: Set<UNNotificationCategory> {
        var categories: [UNNotificationCategory] = [
            category(NotificationCategory.approval, actions: [
                // Allow lets a command run on the user's computer: the device has to be unlocked first. It never opens the app.
                UNNotificationAction(identifier: NotificationActionID.allowOnce, title: "Allow Once", options: [.authenticationRequired]),
                UNNotificationAction(identifier: NotificationActionID.deny, title: "Deny", options: [.destructive]),
            ]),
            category(NotificationCategory.clarifyText, actions: [
                UNTextInputNotificationAction(
                    identifier: NotificationActionID.reply, title: "Answer", options: [],
                    textInputButtonTitle: "Send", textInputPlaceholder: "Your answer"
                ),
            ]),
            // Everything that needs the app (a password, a connection card, a question with several parts): Open takes the chat to
            // the front. Nothing is answered from the banner, so nothing typed or sensitive ever rides in one.
            category(NotificationCategory.input, actions: [
                UNNotificationAction(identifier: NotificationActionID.open, title: "Open", options: [.foreground]),
            ]),
            category(NotificationCategory.finished, actions: []),
            category(NotificationCategory.message, actions: []),
            category(NotificationCategory.room, actions: []),
            category(NotificationCategory.schedule, actions: []),
        ]
        // A category's actions are fixed when it is registered, and a push cannot name its own button titles: the buttons
        // of a question are numbered, and the notification's text lists what each number is.
        for count in 2...NotificationCategory.maxChoices {
            categories.append(category(NotificationCategory.clarifyChoices(count), actions: (0..<count).map { index in
                UNNotificationAction(identifier: NotificationActionID.choice(index), title: "\(index + 1)", options: [])
            }))
        }
        return Set(categories)
    }

    private static func category(_ identifier: String, actions: [UNNotificationAction]) -> UNNotificationCategory {
        UNNotificationCategory(identifier: identifier, actions: actions, intentIdentifiers: [], options: [])
    }
}
