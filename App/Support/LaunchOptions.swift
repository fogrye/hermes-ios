import Foundation

/// Process-level switches read once at launch.
struct LaunchOptions: Equatable {
    /// `-HermesResetState YES`: forget the stored account and local state (UI tests start from the login screen).
    /// Debug builds only.
    var resetState = false
    /// `HERMES_UITEST_SERVER`: pre-fills the gateway URL field. Debug builds only.
    var prefilledServer: String?
    /// `HERMES_UITEST_TOKEN` (with `HERMES_UITEST_SERVER`): signs in at launch with this deployment session token instead of
    /// showing the login screen, so a screenshot audit never types. Debug builds only; not compiled into Release.
    var sessionToken: String?
    /// `HERMES_UITEST_PUSH_TOKEN`: a device token (hex) handed to the notification registry as if the system had delivered it.
    /// The Simulator never answers `registerForRemoteNotifications` (neither callback fires), so without it a Simulator run
    /// cannot register with the server plugin. Debug builds only.
    var pushToken: String?
    /// `HERMES_UITEST_VOICE`: a JSON array of lines the scripted microphone "says" in voice mode, in order. Debug builds
    /// only; not compiled into Release.
    var voiceScript: [String]?
    /// `HERMES_UITEST_GEMINI_WS`: the URL of a local mock of Gemini Live's WebSocket (`scripts/mock/mock_gemini_live.py`).
    /// Voice mode then runs the Gemini Live engine against it. Debug builds only; not compiled into Release.
    var geminiMock: URL?
    /// `HERMES_UITEST_DICTATION`: a JSON array of lines the scripted voice-note recorder "says", in order (a synthesised
    /// microphone, no sound or permission needed). Debug builds only; not compiled into Release.
    var dictationScript: [String]?
    /// The app process is only hosting unit tests: compose nothing, touch no Keychain or network.
    var isHostingUnitTests = false

    static var current: Self {
        let environment = ProcessInfo.processInfo.environment
        var options = Self(isHostingUnitTests: environment["XCTestConfigurationFilePath"] != nil)
        #if DEBUG
        options.resetState = UserDefaults.standard.bool(forKey: "HermesResetState")
        options.prefilledServer = environment["HERMES_UITEST_SERVER"].flatMap { $0.isEmpty ? nil : $0 }
        options.sessionToken = environment["HERMES_UITEST_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        options.pushToken = environment["HERMES_UITEST_PUSH_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        options.voiceScript = environment["HERMES_UITEST_VOICE"]
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        options.geminiMock = environment["HERMES_UITEST_GEMINI_WS"].flatMap { URL(string: $0) }
        options.dictationScript = environment["HERMES_UITEST_DICTATION"]
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        #endif
        return options
    }
}
