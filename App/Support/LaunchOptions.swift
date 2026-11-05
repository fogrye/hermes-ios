import Foundation

/// Process-level switches read once at launch.
struct LaunchOptions: Equatable {
    /// `-HermesResetState YES`: forget the stored account (UI tests start from the login screen).
    var resetState = false
    /// `HERMES_UITEST_SERVER`: pre-fills the gateway URL field.
    var prefilledServer: String?
    /// The app process is only hosting unit tests: compose nothing, touch no Keychain or network.
    var isHostingUnitTests = false

    static var current: LaunchOptions {
        let environment = ProcessInfo.processInfo.environment
        return LaunchOptions(
            resetState: UserDefaults.standard.bool(forKey: "HermesResetState"),
            prefilledServer: environment["HERMES_UITEST_SERVER"].flatMap { $0.isEmpty ? nil : $0 },
            isHostingUnitTests: environment["XCTestConfigurationFilePath"] != nil
        )
    }
}
