import Foundation
import HermesCore

/// What each chat last showed as model, provider, reasoning level and speed, so reopening it paints the right values in
/// the first frame instead of a default that flips when `session.resume` answers. Kept per server on the device, per
/// (profile, session id); the default profile's entries keep the bare session id they were stored under.
@MainActor
final class ModelSnapshotStore {
    private struct Stored: Codable {
        var order: [String] = []
        var entries: [String: ModelControls.Remembered] = [:]
    }

    private static let limit = 300

    private var stored: Stored
    private let defaults: UserDefaults
    private let storageKey: String

    init(server: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        storageKey = "hermes.model-snapshots.\(server)"
        stored = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
    }

    func snapshot(for key: SessionKey) -> ModelControls.Remembered? { stored.entries[key.storageKey] }

    func save(_ remembered: ModelControls.Remembered, for key: SessionKey) {
        let storedID = key.storageKey
        guard stored.entries[storedID] != remembered else { return }
        if stored.entries.updateValue(remembered, forKey: storedID) == nil {
            stored.order.append(storedID)
            if stored.order.count > Self.limit {
                let evicted = stored.order.removeFirst()
                stored.entries[evicted] = nil
            }
        }
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: storageKey) }
    }
}
