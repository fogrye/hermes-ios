#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation
import HermesCore

/// Full-duplex voice audio: echo-cancelled microphone capture (16 kHz s16le frames) and queued PCM playback on one engine.
/// `VoiceAudioEngine(playbackOnly: true)` is the Read aloud configuration: no input node, no voice processing.
///
/// This is the main-actor face of the engine. Every call returns at once: the work (session activation, voice processing,
/// building and starting engines, PCM conversion and scheduling) happens in `VoiceAudioCore` on a queue of its own, fed
/// through one ordered command channel. What the callers read back (`isPlaying`, the output level, `drained()`) is a
/// mirror the core updates through `VoiceAudioHub`, one coalesced main-actor turn per burst of changes.
@MainActor
public final class VoiceAudioEngine: VoiceAudio {
    /// Where the engine writes the output level (≤ 20 Hz); set through `setLevels`.
    private var levels: VoiceLevels?

    private let tuning: VoiceTuning
    private let mic: VoiceMicTap
    private let hub = VoiceAudioHub()
    private let commands: AsyncStream<VoiceAudioCommand>.Continuation
    private var reportTask: Task<Void, Never>?

    // Playback mirror. `generation` counts the times everything queued was dropped (stop, new rate); `seq` numbers the
    // chunks; the core reports the newest chunk after which nothing is queued (`idleThrough`).
    private var generation = 0
    private var nextSeq = 0
    private var idleThrough = -1
    private var outputRate: Double
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    public init(playbackOnly: Bool = false, tuning: VoiceTuning = .standard) {
        self.tuning = tuning
        outputRate = tuning.defaultSpeechSampleRate
        mic = VoiceMicTap(tuning: tuning)
        let (stream, sink) = AsyncStream.makeStream(of: VoiceAudioCommand.self, bufferingPolicy: .unbounded)
        commands = sink
        let core = VoiceAudioCore(playbackOnly: playbackOnly, tuning: tuning, hub: hub, mic: mic)
        Task { await core.run(stream) }
        let wakeups = hub.wakeups
        reportTask = Task { [weak self] in
            for await _ in wakeups {
                guard let self else { return }
                self.applyReport()
            }
        }
    }

    deinit {
        commands.finish()
        hub.finish()
    }

    public func setLevels(_ levels: VoiceLevels?) {
        self.levels = levels
    }

    // MARK: VoiceAudio

    public var isPlaying: Bool { idleThrough < nextSeq - 1 }

    public func start(duplex: VoiceDuplex) async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
            commands.yield(.start(duplex, reply))
        }
    }

    public func stop() {
        commands.yield(.stop)
        mic.setContinuation(nil)
        hub.setEvents(nil)
        dropPlayback()
    }

    public func microphone() -> AsyncStream<VoiceMicFrame> {
        let (stream, continuation) = AsyncStream<VoiceMicFrame>.makeStream(bufferingPolicy: .bufferingNewest(256))
        mic.setContinuation(continuation)
        return stream
    }

    public func events() -> AsyncStream<VoiceAudioEvent> {
        let (stream, continuation) = AsyncStream<VoiceAudioEvent>.makeStream()
        hub.setEvents(continuation)
        return stream
    }

    /// Playback volume, 0…1 (clamped); kept across engine rebuilds.
    public func setOutputVolume(_ volume: Float) {
        commands.yield(.setOutputVolume(min(max(volume, 0), 1)))
    }

    public func setInputMuted(_ muted: Bool) {
        mic.setMuted(muted)
        commands.yield(.setInputMuted(muted))
    }

    /// Re-applies the session and rebuilds the engine (after an interruption or a failure).
    public func resume() async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
            commands.yield(.resume(reply))
        }
    }

    // MARK: Playback

    /// Queues s16le mono PCM. A chunk at a different rate drops what is still queued.
    public func play(_ pcm: Data, sampleRate: Double) {
        guard sampleRate > 0 else { return }
        if abs(sampleRate - outputRate) >= 0.5 {
            outputRate = sampleRate
            generation += 1
            idleThrough = nextSeq - 1
        }
        commands.yield(.play(pcm, sampleRate: sampleRate, generation: generation, seq: nextSeq))
        nextSeq += 1
    }

    /// Returns when everything queued has played (or the core's watchdog released it 10 s after it should have ended).
    public func drained() async {
        guard isPlaying else { return }
        await withCheckedContinuation { drainWaiters.append($0) }
    }

    public func stopPlayback() {
        generation += 1
        commands.yield(.stopPlayback(generation: generation))
        dropPlayback()
    }

    /// Everything submitted so far counts as played or dropped.
    private func dropPlayback() {
        idleThrough = nextSeq - 1
        if levels?.output != 0 { levels?.output = 0 }
        wakeDrainWaiters()
    }

    private func applyReport() {
        let report = hub.snapshot()
        if let levels, levels.output != report.outputLevel { levels.output = report.outputLevel }
        if report.generation == generation, report.idleThrough > idleThrough { idleThrough = report.idleThrough }
        wakeDrainWaiters()
    }

    private func wakeDrainWaiters() {
        guard !isPlaying, !drainWaiters.isEmpty else { return }
        let waiters = drainWaiters
        drainWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
#endif
