import Foundation

/// Connects the Lock Screen buttons (`AllowApprovalOnceIntent`, `DenyApprovalIntent`) to the signed-in session.
///
/// The system runs those intents in this app's process and launches it in the background when it is not running, so the
/// session may not exist yet: the bridge restores the stored account (`AppModel.launch`), waits for the session and
/// lets its `LiveActivityCoordinator` answer, which reads the request back from the server first.
@MainActor
enum LiveActivityIntentBridge {
    /// Installed once by the composition root, before any intent can run.
    static func install(model: AppModel) {
        ApprovalIntentRelay.install { [weak model] answer in
            await handle(answer, model: model)
        }
    }

    static func handle(_ answer: ApprovalAnswer, model: AppModel?) async {
        guard let model else { return }
        // A no-op unless the app was launched just for this intent.
        await model.launch()
        guard case let .signedIn(session) = model.phase else {
            AppLog.liveActivity.error("an approval was answered from the Lock Screen, but nobody is signed in")
            return
        }
        session.begin()
        let outcome = await session.liveActivity.answer(answer)
        AppLog.liveActivity.notice("Lock Screen answer \(answer.choice.rawValue, privacy: .public): \(String(describing: outcome), privacy: .private)")
    }
}
