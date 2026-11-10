import Foundation

/// A private `UserDefaults` suite that removes its preferences file when the test lets go of it. A plain suite leaves
/// `~/Library/Preferences/<suite>.plist` behind on the Mac that runs `swift test`.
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
