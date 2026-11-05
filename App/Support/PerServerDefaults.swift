import Foundation

/// One `Codable` value kept in `UserDefaults` under `<prefix><server>`: every gateway has its own copy. A value that
/// cannot be decoded reads as absent.
struct PerServerDefaults<Value: Codable> {
    private let defaults: UserDefaults
    private let key: String

    /// `server` is the account's base URL (`ServerAddress.description`).
    init(prefix: String, server: String, defaults: UserDefaults) {
        self.defaults = defaults
        key = prefix + server
    }

    func load() -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    func save(_ value: Value) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
