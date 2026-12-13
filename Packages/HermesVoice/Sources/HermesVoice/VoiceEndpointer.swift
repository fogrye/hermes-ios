import Foundation

/// Silence-based utterance endpointing: the silence handling of Desktop's `use-mic-recorder.ts`, as a pure state
/// machine fed `(level, now)`.
///
/// A level at or above `speechLevel` is speech and clears the silence run. After speech, `silenceHold` of quiet ends
/// the utterance; with no speech at all, `idleRestart` of quiet asks for a fresh utterance. An utterance is cut after
/// `maxUtterance`. Once an event fired nothing more is reported until `reset(at:)`.
public struct VoiceEndpointer: Sendable {
    public enum Event: Hashable, Sendable {
        case utteranceEnded(forced: Bool)
        case idleRestart
    }

    private let silenceHold: Duration
    private let tuning: VoiceTuning
    private var startedAt: ContinuousClock.Instant?
    private var quietSince: ContinuousClock.Instant?
    private var fired = false
    public private(set) var heardSpeech = false

    public init(silenceHold: Duration, tuning: VoiceTuning = .standard) {
        self.silenceHold = silenceHold
        self.tuning = tuning
    }

    /// Starts a new utterance.
    public mutating func reset(at now: ContinuousClock.Instant) {
        startedAt = now
        quietSince = nil
        heardSpeech = false
        fired = false
    }

    public mutating func level(_ level: Float, at now: ContinuousClock.Instant) -> Event? {
        guard !fired else { return nil }
        let start = startedAt ?? now
        startedAt = start
        if level >= tuning.speechLevel {
            noteSpeech()
        } else if quietSince == nil {
            quietSince = now
        }
        if now - start >= tuning.maxUtterance {
            fired = true
            return .utteranceEnded(forced: true)
        }
        guard level < tuning.speechLevel else { return nil }
        if heardSpeech {
            if let quiet = quietSince, now - quiet >= silenceHold {
                fired = true
                return .utteranceEnded(forced: false)
            }
        } else if now - start >= tuning.idleRestart {
            fired = true
            return .idleRestart
        }
        return nil
    }

    /// A changed partial transcript counts as speech activity.
    public mutating func noteRecognizerActivity(at now: ContinuousClock.Instant) {
        guard !fired else { return }
        if startedAt == nil { startedAt = now }
        noteSpeech()
    }

    private mutating func noteSpeech() {
        heardSpeech = true
        quietSince = nil
    }
}
