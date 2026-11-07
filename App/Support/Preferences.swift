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

/// What the Send button does while Hermes is working. The extra "Add to queue" button always queues.
enum BusySendBehavior: String, CaseIterable, Identifiable {
    /// Steer the running turn (`session.steer`, delivered after its next tool call); a plain send when the turn just ended.
    case deliverNow
    /// Hold the message on this device and send it when the turn ends.
    case addToQueue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deliverNow: "Delivers now"
        case .addToQueue: "Adds to queue"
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
        static let busySend = "preferences.busySend"
        static let chatGrouping = "preferences.chatGrouping"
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

    /// What the Send button does while Hermes is working.
    var busySend: BusySendBehavior {
        didSet { defaults.set(busySend.rawValue, forKey: Key.busySend) }
    }

    /// What Return does on a hardware keyboard (the composer reads the same key through `@AppStorage`).
    var returnKey: ReturnKeyMode {
        didSet { defaults.set(returnKey.rawValue, forKey: ReturnKeyMode.storageKey) }
    }

    /// How the Chats list groups its rows: by date (the default) or by project, as Desktop's "Group by".
    var chatGrouping: ChatGrouping {
        didSet { defaults.set(chatGrouping.rawValue, forKey: Key.chatGrouping) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showReasoning = defaults.object(forKey: Key.showReasoning) as? Bool ?? true
        showToolActivity = defaults.object(forKey: Key.showToolActivity) as? Bool ?? true
        dictationEngine = defaults.string(forKey: Key.dictationEngine).flatMap(DictationEngine.init(rawValue:)) ?? .onDevice
        liveActivitiesEnabled = defaults.object(forKey: Key.liveActivitiesEnabled) as? Bool ?? true
        busySend = defaults.string(forKey: Key.busySend).flatMap(BusySendBehavior.init(rawValue:)) ?? .deliverNow
        returnKey = defaults.string(forKey: ReturnKeyMode.storageKey).flatMap(ReturnKeyMode.init(rawValue:)) ?? .default
        chatGrouping = defaults.string(forKey: Key.chatGrouping).flatMap(ChatGrouping.init(rawValue:)) ?? .date
    }
}
