#if os(iOS) || os(watchOS)
import Foundation
import Synchronization

/// What the main-actor `VoiceAudioEngine` sends to its `VoiceAudioCore`: applied in order, off the main thread.
enum VoiceAudioCommand: Sendable {
    case start(VoiceDuplex, CheckedContinuation<Void, any Error>)
    case resume(CheckedContinuation<Void, any Error>)
    case stop
    /// `generation` and `seq` come from the engine's playback mirror (see `VoiceAudioEngine`).
    case play(Data, sampleRate: Double, generation: Int, seq: Int)
    case stopPlayback(generation: Int)
    case setInputMuted(Bool)
    case setOutputVolume(Float)
}

/// The way back from the audio core (and the real-time taps) to the main actor. Everything the main actor needs is a
/// snapshot (`CoalescedState`), and its wake-up is coalesced: any number of updates between two main-actor turns cost one turn.
final class VoiceAudioHub: Sendable {
    struct Snapshot: Sendable {
        /// The newest output level (0 when playback ended).
        var outputLevel: Float = 0
        /// In `generation`, every chunk up to and including `idleThrough` has played or been dropped and nothing is queued.
        var generation = 0
        var idleThrough = -1
    }

    private let state = CoalescedState(Snapshot())
    private let eventSink = Mutex<AsyncStream<VoiceAudioEvent>.Continuation?>(nil)

    /// One element per burst of updates; consume with `snapshot()`.
    var wakeups: AsyncStream<Void> { state.wakeups }

    func snapshot() -> Snapshot { state.snapshot() }

    func publishLevel(_ level: Float) {
        state.update { $0.outputLevel = level }
    }

    func publishIdle(generation: Int, through seq: Int) {
        state.update {
            $0.outputLevel = 0
            $0.generation = generation
            $0.idleThrough = seq
        }
    }

    // MARK: Events

    /// Replaces the event stream (the previous one finishes).
    func setEvents(_ continuation: AsyncStream<VoiceAudioEvent>.Continuation?) {
        let previous = eventSink.withLock { sink -> AsyncStream<VoiceAudioEvent>.Continuation? in
            defer { sink = continuation }
            return sink
        }
        previous?.finish()
    }

    func emit(_ event: VoiceAudioEvent) {
        eventSink.withLock { $0 }?.yield(event)
    }

    func finish() {
        setEvents(nil)
        state.finish()
    }
}
#endif
