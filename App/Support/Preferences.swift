import Foundation
import Observation

/// Which engine turns voice notes into text.
enum DictationEngine: String, CaseIterable, Identifiable {
    /// Apple Speech on this device; falls back to the server when unavailable.
    case onDevice
    /// The Hermes host's STT provider (`/api/audio/transcribe`); falls back to on-device when the host has none.
    case server

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onDevice: "On this iPhone"
        case .server: "Hermes server"
        }
    }
}

/// Typed, persisted user preferences. One instance per app process.
@Observable
final class Preferences {
    private enum Key {
        static let showReasoning = "preferences.showReasoning"
        static let showToolActivity = "preferences.showToolActivity"
        static let dictationEngine = "preferences.dictationEngine"
        static let liveActivitiesEnabled = "preferences.liveActivitiesEnabled"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var showReasoning: Bool {
        didSet { defaults.set(showReasoning, forKey: Key.showReasoning) }
    }

    var showToolActivity: Bool {
        didSet { defaults.set(showToolActivity, forKey: Key.showToolActivity) }
    }

    /// Shows running turns as Live Activities on the Lock Screen and in the Dynamic Island.
    var liveActivitiesEnabled: Bool {
        didSet { defaults.set(liveActivitiesEnabled, forKey: Key.liveActivitiesEnabled) }
    }

    var dictationEngine: DictationEngine {
        didSet { defaults.set(dictationEngine.rawValue, forKey: Key.dictationEngine) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showReasoning = defaults.object(forKey: Key.showReasoning) as? Bool ?? true
        showToolActivity = defaults.object(forKey: Key.showToolActivity) as? Bool ?? true
        dictationEngine = defaults.string(forKey: Key.dictationEngine).flatMap(DictationEngine.init(rawValue:)) ?? .onDevice
        liveActivitiesEnabled = defaults.object(forKey: Key.liveActivitiesEnabled) as? Bool ?? true
    }
}
