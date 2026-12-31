import CryptoKit
import Foundation
import HermesCore

/// What the Watch keeps between launches, so the first frame of a launch is already final: the agents, the recent chats and
/// the model list of the last session (a small JSON file in `Caches/`, replaceable: losing it only means the lists fill in
/// once the server answers) and the Watch's own settings (`UserDefaults`). The account itself lives in the Keychain.
struct WatchSnapshot: Codable, Sendable {
    struct Chat: Codable, Sendable {
        var key: SessionKey
        var title: String
        /// The agent's profile name (the key's own profile, `""` for the default agent).
        var profile: String
        var lastActive: Date?
        var waitingForYou: Bool
    }

    /// The server the lists came from: another server's lists are never shown.
    var server: String
    var agents: [WatchAgent]
    /// The `hermes-bots` revision each agent's photo was made from, so an unchanged photo is not fetched again.
    var photoRevisions: [String: Int]
    var chats: [Chat]
    var models: [String]
    /// The provider of each model of `models` (a new chat with a picked model names it).
    var modelProviders: [String: String]
}

enum WatchStorage {
    private static let settingsKey = "xyz.kuvshynov.hermes.watch.settings"
    private static let handoffProfileKey = "xyz.kuvshynov.hermes.watch.handoffProfile"
    private static let accountDigestKey = "xyz.kuvshynov.hermes.watch.accountDigest"

    // MARK: Settings

    static func loadSettings() -> WatchSettings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let settings = try? JSONDecoder().decode(WatchSettings.self, from: data)
        else { return WatchSettings() }
        return settings
    }

    static func save(_ settings: WatchSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: settingsKey)
    }

    // MARK: Hand-off

    /// The iPhone's agent for new chats, from the last hand-off.
    static func loadHandoffProfile() -> String? {
        UserDefaults.standard.string(forKey: handoffProfileKey)
    }

    private static let phoneDeviceKey = "xyz.kuvshynov.hermes.watch.phoneDeviceID"

    static func loadPhoneDeviceID() -> String? {
        UserDefaults.standard.string(forKey: phoneDeviceKey)
    }

    static func save(phoneDeviceID: String?) {
        UserDefaults.standard.set(phoneDeviceID, forKey: phoneDeviceKey)
    }

    static func save(handoffProfile: String?) {
        if let handoffProfile {
            UserDefaults.standard.set(handoffProfile, forKey: handoffProfileKey)
        } else {
            UserDefaults.standard.removeObject(forKey: handoffProfileKey)
        }
    }

    /// Identifies the account the last hand-off carried (never the account itself: its tokens stay in the Keychain). The Watch
    /// refreshes its own tokens, so a hand-off that repeats what it already received must not replace them.
    static func loadAccountDigest() -> String? {
        UserDefaults.standard.string(forKey: accountDigestKey)
    }

    static func save(accountDigest: String) {
        UserDefaults.standard.set(accountDigest, forKey: accountDigestKey)
    }

    static func digest(of account: Account?) -> String {
        guard let account else { return "none" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(account) else { return "unreadable" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Snapshot

    private static var snapshotURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("watch-snapshot.json")
    }

    static func loadSnapshot() -> WatchSnapshot? {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WatchSnapshot.self, from: data)
    }

    static func write(_ snapshot: WatchSnapshot) {
        guard let url = snapshotURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func eraseSnapshot() {
        guard let url = snapshotURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
