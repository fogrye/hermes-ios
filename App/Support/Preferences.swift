import Foundation
import HermesCore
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

/// What the Send button does while Hermes is working. "Add to Queue" in Send's long-press menu always queues.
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

/// How a voice conversation takes the user's turn.
enum VoiceTalkMode: String, CaseIterable, Identifiable {
    /// Listens all the time; a pause ends the message.
    case handsFree
    /// Speech is captured only while the talk button is held.
    case holdToTalk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .handsFree: "Hands-Free"
        case .holdToTalk: "Hold to Talk"
        }
    }
}

/// How long a pause ends the user's message in hands-free mode.
enum VoicePauseLength: String, CaseIterable, Identifiable {
    case short
    case normal
    case long

    var id: String { rawValue }

    var title: String {
        switch self {
        case .short: "Short"
        case .normal: "Normal"
        case .long: "Long"
        }
    }

    var duration: Duration {
        switch self {
        case .short: .milliseconds(800)
        case .normal: .milliseconds(1250)
        case .long: .seconds(2)
        }
    }
}

/// Whose voice reads the replies aloud.
enum VoiceSpeechSource: String, CaseIterable, Identifiable {
    /// The Hermes host's text-to-speech; falls back to this iPhone's voice when it can't speak.
    case server
    /// This iPhone's system voice.
    case onDevice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .server: "Hermes server"
        case .onDevice: "On this iPhone"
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
        static let voiceTalkMode = "preferences.voice.talkMode"
        static let voicePause = "preferences.voice.pause"
        static let voiceBargeIn = "preferences.voice.bargeIn"
        static let voiceSpeechSource = "preferences.voice.speech"
        static let voiceSounds = "preferences.voice.sounds"
        static let voiceApproveByVoice = "preferences.voice.approveByVoice"
        static let workingIndicator = "preferences.workingIndicator"
        static let notifyNeedsInput = "preferences.notify.needsInput"
        static let notifyFinished = "preferences.notify.finished"
        static let notifyOtherClient = "preferences.notify.otherClient"
        static let notifySchedule = "preferences.notify.schedule"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var showReasoning: Bool {
        didSet { defaults.set(showReasoning, forKey: Key.showReasoning) }
    }

    var showToolActivity: Bool {
        didSet { defaults.set(showToolActivity, forKey: Key.showToolActivity) }
    }

    /// The glyph before "Thinking" while Hermes works.
    var workingIndicator: WorkingIndicatorStyle {
        didSet { defaults.set(workingIndicator.rawValue, forKey: Key.workingIndicator) }
    }

    /// Shows running turns as Live Activities on the Lock Screen and in the Dynamic Island.
    var liveActivitiesEnabled: Bool {
        didSet { defaults.set(liveActivitiesEnabled, forKey: Key.liveActivitiesEnabled) }
    }

    var dictationEngine: DictationEngine {
        didSet { defaults.set(dictationEngine.rawValue, forKey: Key.dictationEngine) }
    }

    /// Notifications (the server's plugin sends them): an approval or a question waits for an answer.
    var notifyNeedsInput: Bool {
        didSet { defaults.set(notifyNeedsInput, forKey: Key.notifyNeedsInput) }
    }

    /// A reply finished while the user was away from that chat.
    var notifyFinished: Bool {
        didSet { defaults.set(notifyFinished, forKey: Key.notifyFinished) }
    }

    /// A message from another device, or from a bot in a group chat.
    var notifyOtherClient: Bool {
        didSet { defaults.set(notifyOtherClient, forKey: Key.notifyOtherClient) }
    }

    /// A scheduled job finished or failed.
    var notifySchedule: Bool {
        didSet { defaults.set(notifySchedule, forKey: Key.notifySchedule) }
    }

    /// The four switches as the server's registration carries them.
    var notificationEvents: NotificationEventPreferences {
        NotificationEventPreferences(
            needsInput: notifyNeedsInput, finished: notifyFinished, otherClient: notifyOtherClient, schedule: notifySchedule
        )
    }

    /// What the Send button does while Hermes is working.
    var busySend: BusySendBehavior {
        didSet { defaults.set(busySend.rawValue, forKey: Key.busySend) }
    }

    var voiceTalkMode: VoiceTalkMode {
        didSet { defaults.set(voiceTalkMode.rawValue, forKey: Key.voiceTalkMode) }
    }

    var voicePause: VoicePauseLength {
        didSet { defaults.set(voicePause.rawValue, forKey: Key.voicePause) }
    }

    /// Speaking over a reply interrupts it.
    var voiceBargeIn: Bool {
        didSet { defaults.set(voiceBargeIn, forKey: Key.voiceBargeIn) }
    }

    var voiceSpeechSource: VoiceSpeechSource {
        didSet { defaults.set(voiceSpeechSource.rawValue, forKey: Key.voiceSpeechSource) }
    }

    /// Short tones when listening starts, a reply needs the user, and the conversation ends.
    var voiceSounds: Bool {
        didSet { defaults.set(voiceSounds, forKey: Key.voiceSounds) }
    }

    /// Answer an approval by saying "approve" or "deny" (a spoken prompt asks); off leaves it a tap on the card.
    var voiceApproveByVoice: Bool {
        didSet { defaults.set(voiceApproveByVoice, forKey: Key.voiceApproveByVoice) }
    }

    /// What Return does on a hardware keyboard (the composer reads the same key through `@AppStorage`).
    var returnKey: ReturnKeyMode {
        didSet { defaults.set(returnKey.rawValue, forKey: ReturnKeyMode.storageKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showReasoning = defaults.object(forKey: Key.showReasoning) as? Bool ?? true
        showToolActivity = defaults.object(forKey: Key.showToolActivity) as? Bool ?? true
        dictationEngine = defaults.string(forKey: Key.dictationEngine).flatMap(DictationEngine.init(rawValue:)) ?? .onDevice
        liveActivitiesEnabled = defaults.object(forKey: Key.liveActivitiesEnabled) as? Bool ?? true
        busySend = defaults.string(forKey: Key.busySend).flatMap(BusySendBehavior.init(rawValue:)) ?? .deliverNow
        voiceTalkMode = defaults.string(forKey: Key.voiceTalkMode).flatMap(VoiceTalkMode.init(rawValue:)) ?? .handsFree
        voicePause = defaults.string(forKey: Key.voicePause).flatMap(VoicePauseLength.init(rawValue:)) ?? .normal
        voiceBargeIn = defaults.object(forKey: Key.voiceBargeIn) as? Bool ?? true
        voiceSpeechSource = defaults.string(forKey: Key.voiceSpeechSource).flatMap(VoiceSpeechSource.init(rawValue:)) ?? .server
        voiceSounds = defaults.object(forKey: Key.voiceSounds) as? Bool ?? true
        voiceApproveByVoice = defaults.object(forKey: Key.voiceApproveByVoice) as? Bool ?? true
        workingIndicator = defaults.string(forKey: Key.workingIndicator).flatMap(WorkingIndicatorStyle.init(rawValue:)) ?? .kaomoji
        notifyNeedsInput = defaults.object(forKey: Key.notifyNeedsInput) as? Bool ?? true
        notifyFinished = defaults.object(forKey: Key.notifyFinished) as? Bool ?? true
        notifyOtherClient = defaults.object(forKey: Key.notifyOtherClient) as? Bool ?? true
        notifySchedule = defaults.object(forKey: Key.notifySchedule) as? Bool ?? true
        returnKey = defaults.string(forKey: ReturnKeyMode.storageKey).flatMap(ReturnKeyMode.init(rawValue:)) ?? .default
    }
}
