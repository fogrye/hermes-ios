import Foundation
@testable import Hermes

/// A private `UserDefaults` suite that removes its preferences file when the test lets go of it (a plain suite leaves a
/// `<suite>.plist` behind in the preferences folder of whatever runs the tests).
final class ScratchDefaults: UserDefaults {
    private let domain: String

    init?(prefix: String) {
        let domain = "\(prefix).\(UUID().uuidString)"
        self.domain = domain
        super.init(suiteName: domain)
        removePersistentDomain(forName: domain)
    }

    // Not `self`: a method called on an object that is being freed may retain it, which is fatal.
    deinit { UserDefaults.standard.removePersistentDomain(forName: domain) }
}

/// Preferences for tests: every call returns a fresh, empty `UserDefaults` suite, so no test reads or writes the
/// app's real (`.standard`) preferences, and tests never see each other's values. The suite deletes itself once the
/// test has released it.
enum TestDefaults {
    static func make(prefix: String = "hermes-tests") -> UserDefaults {
        ScratchDefaults(prefix: prefix) ?? .standard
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
