import AppIntents
import Foundation
import Synchronization

/// What a Lock Screen button, Siri or a Shortcut asks of the voice conversation.
nonisolated enum VoiceIntentAction: String, Sendable {
    case toggleMute, end, start
}

/// Hands an action from an intent to the app. The system runs a `LiveActivityIntent` in the app's own process, where the
/// composition root installs the handler; in the widget extension no handler exists and the action goes nowhere.
nonisolated enum VoiceIntentRelay {
    private static let handler = Mutex<(@Sendable (VoiceIntentAction) async -> Void)?>(nil)

    static func install(_ newHandler: @escaping @Sendable (VoiceIntentAction) async -> Void) {
        handler.withLock { $0 = newHandler }
    }

    static func deliver(_ action: VoiceIntentAction) async {
        guard let current = handler.withLock({ $0 }) else { return }
        await current(action)
    }
}

/// "Mute" / "Unmute" on the voice Live Activity.
struct ToggleVoiceMuteIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mute Microphone"
    static let description = IntentDescription("Mutes or unmutes the microphone during a Hermes voice conversation.")
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    func perform() async throws -> some IntentResult {
        await VoiceIntentRelay.deliver(.toggleMute)
        return .result()
    }
}

/// "End" on the voice Live Activity.
struct EndVoiceSessionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "End Voice Conversation"
    static let description = IntentDescription("Ends the Hermes voice conversation.")
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    func perform() async throws -> some IntentResult {
        await VoiceIntentRelay.deliver(.end)
        return .result()
    }
}
