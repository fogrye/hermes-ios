import Foundation
import HermesCore

/// What each chat last showed as model, provider, reasoning level and speed, so reopening it paints the right values in
/// the first frame instead of a default that flips when `session.resume` answers. Kept per server on the device, per
/// (profile, session id); the default profile's entries keep the bare session id they were stored under. Bounded: the
/// least recently saved chat is dropped first.
@MainActor
final class ModelSnapshotStore {
    private struct Stored: Codable {
        /// Storage keys, least recently saved first.
        var order: [String] = []
        var entries: [String: ModelControls.Remembered] = [:]
    }

    private static let limit = 300

    private var stored: Stored
    private let storage: PerServerDefaults<Stored>

    init(server: String, defaults: UserDefaults) {
        storage = PerServerDefaults(prefix: "hermes.model-snapshots.", server: server, defaults: defaults)
        stored = storage.load() ?? Stored()
    }

    func snapshot(for key: SessionKey) -> ModelControls.Remembered? { stored.entries[key.storageKey] }

    func save(_ remembered: ModelControls.Remembered, for key: SessionKey) {
        let storedID = key.storageKey
        guard stored.entries[storedID] != remembered else { return }
        stored.entries[storedID] = remembered
        stored.order.removeAll { $0 == storedID }
        stored.order.append(storedID)
        while stored.order.count > Self.limit { stored.entries[stored.order.removeFirst()] = nil }
        storage.save(stored)
    }
}
