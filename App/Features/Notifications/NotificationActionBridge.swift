import Foundation

/// Connects a notification's buttons to the signed-in session. The system launches the app in the background for an action,
/// so the session may not exist yet: the bridge restores the stored account (`AppModel.launch`), waits for the session and lets
/// its `NotificationAnswerer` answer. The same shape as `LiveActivityIntentBridge`.
@MainActor
enum NotificationActionBridge {
    /// Installed once by the composition root, before the system can deliver a response.
    static func install(model: AppModel, router: NotificationRouter = .shared) {
        router.handleAnswer = { [weak model] command, payload in
            await handle(command, payload: payload, model: model)
        }
        router.isInFront = { [weak model] payload in
            guard let model, case let .signedIn(session) = model.phase, let thread = payload.threadID else { return false }
            guard payload.server == nil || payload.server == session.serverID else { return false }
            return session.openChats.isOpen(thread)
        }
    }

    static func handle(_ command: NotificationCommand, payload: NotificationPayload, model: AppModel?) async {
        guard let model else { return }
        // A no-op unless the app was launched just for this response.
        await model.launch()
        guard case let .signedIn(session) = model.phase else {
            AppLog.notifications.error("a notification was answered, but nobody is signed in")
            return
        }
        // A notification of another server is not this account's to answer.
        guard payload.server == nil || payload.server == session.serverID else {
            AppLog.notifications.notice("a notification of another server was answered here: ignored")
            return
        }
        session.begin()
        let outcome = await session.notificationAnswers.answer(command, payload: payload)
        AppLog.notifications.notice("notification answer: \(String(describing: outcome), privacy: .private)")
        switch outcome {
        case .answered, .alreadyAnswered:
            if let thread = payload.threadID { await session.notifications.removeDeliveredNotifications(threadID: thread) }
        case let .needsApp(reason):
            session.notifications.postNeedsApp(for: payload, text: reason)
        case .unavailable:
            session.notifications.postNeedsApp(for: payload, text: "Hermes couldn't be reached. Tap to open the chat and answer.")
        }
    }
}
