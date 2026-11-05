import Foundation
@testable import Hermes

/// Preferences for tests: every call returns a fresh, empty `UserDefaults` suite, so no test reads or writes the
/// app's real (`.standard`) preferences, and tests never see each other's values.
enum TestDefaults {
    static func make() -> UserDefaults {
        let name = "hermes-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

extension LocalPinStore {
    /// Pins kept in a private suite.
    static func isolated(server: String = "https://test.example") -> LocalPinStore {
        LocalPinStore(server: server, defaults: TestDefaults.make())
    }
}

extension ModelFilterStore {
    /// A filter kept in a private suite.
    static func ephemeral(server: String = "https://test.example") -> ModelFilterStore {
        ModelFilterStore(server: server, defaults: TestDefaults.make())
    }
}
