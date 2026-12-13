import AppIntents

/// "Talk to Hermes": opens the app and starts a voice conversation in a new chat (Siri, Shortcuts, the Action button).
struct StartVoiceChatIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Hermes"
    static let description = IntentDescription("Starts a hands-free voice conversation with Hermes.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await VoiceIntentRelay.deliver(.start)
        return .result()
    }
}

struct HermesShortcuts: AppShortcutsProvider {
    // `AppShortcut` alone names the keyboard-shortcut enum of the app; the framework's type is qualified.
    static var appShortcuts: [AppIntents.AppShortcut] {
        AppIntents.AppShortcut(
            intent: StartVoiceChatIntent(),
            phrases: ["Talk to \(.applicationName)", "Start a voice chat with \(.applicationName)"],
            shortTitle: "Talk to Hermes",
            systemImageName: "waveform"
        )
    }
}
