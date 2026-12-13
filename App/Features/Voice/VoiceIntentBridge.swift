import Foundation

/// Connects the voice Live Activity's buttons and "Talk to Hermes" to the signed-in session. Like
/// `LiveActivityIntentBridge`, it may run in a process launched in the background just for the intent.
@MainActor
enum VoiceIntentBridge {
    /// Installed once by the composition root, before any intent can run.
    static func install(model: AppModel) {
        VoiceIntentRelay.install { [weak model] action in
            await handle(action, model: model)
        }
    }

    static func handle(_ action: VoiceIntentAction, model: AppModel?) async {
        guard let model else { return }
        // A no-op unless the app was launched just for this intent.
        await model.launch()
        guard case let .signedIn(session) = model.phase else { return }
        switch action {
        case .toggleMute, .end:
            await session.voice.handle(action)
        case .start:
            session.begin()
            session.voice.requestStart()
        }
    }
}
