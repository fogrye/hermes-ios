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
}

/// The way back from the audio core (and the real-time taps) to the main actor. Everything the main actor needs is a
/// snapshot, and a wake-up that is coalesced: any number of updates between two main-actor turns cost one turn.
final class VoiceAudioHub: Sendable {
    struct Snapshot: Sendable {
        /// The newest output level (0 when playback ended).
        var outputLevel: Float = 0
        /// In `generation`, every chunk up to and including `idleThrough` has played or been dropped and nothing is queued.
        var generation = 0
        var idleThrough = -1
    }

    /// One element per burst of updates; consume with `snapshot()`.
    let wakeups: AsyncStream<Void>
    private let wakeup: AsyncStream<Void>.Continuation
    private let state = Mutex(Snapshot())
    private let eventSink = Mutex<AsyncStream<VoiceAudioEvent>.Continuation?>(nil)

    init() {
        (wakeups, wakeup) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    func snapshot() -> Snapshot { state.withLock { $0 } }

    func publishLevel(_ level: Float) {
        state.withLock { $0.outputLevel = level }
        wakeup.yield()
    }

    func publishIdle(generation: Int, through seq: Int) {
        state.withLock { state in
            state.outputLevel = 0
            state.generation = generation
            state.idleThrough = seq
        }
        wakeup.yield()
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
        wakeup.finish()
    }
}
#endif
