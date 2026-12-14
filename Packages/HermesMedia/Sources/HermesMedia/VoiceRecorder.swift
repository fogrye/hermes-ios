#if os(iOS)
import Foundation
import HermesCore
import HermesVoice
import Observation

/// Push-to-talk recorder: AAC `.m4a`, mono, 16 kHz, in the temporary directory.
///
/// This is the main-actor face of the recorder. Every call returns at once: the work (microphone permission, activating the
/// audio session, preparing and starting the `AVAudioRecorder`, reading its meter, finishing the file, releasing the session)
/// happens in `DictationRecorderCore` on a queue of its own, fed through one ordered command channel. What the views read
/// (`isRecording`, `levels`, `elapsed`) is a mirror the core updates through a coalesced snapshot, ~20 times a second.
///
/// Auto-stop (5 minutes) and audio-session interruptions end the recording gracefully: `isRecording` turns `false`
/// and the finished file is held until the owner calls `stop()` (which returns it) or `cancel()` (which deletes it).
@MainActor
@Observable
public final class VoiceRecorder: VoiceRecording {
    nonisolated public static let maximumDuration: TimeInterval = 5 * 60
    nonisolated public static let mimeType = "audio/mp4"

    public private(set) var isRecording = false
    /// The microphone level (`input`); its own object, so level ticks re-evaluate only the meter.
    @ObservationIgnored public let levels = VoiceLevels()
    /// Whole seconds: the display does not need more, and the recording bar re-evaluates once a second, not at the meter's rate.
    public private(set) var elapsed: TimeInterval = 0

    @ObservationIgnored private let commands: AsyncStream<DictationCommand>.Continuation
    @ObservationIgnored private let hub = CoalescedState(DictationSnapshot())
    @ObservationIgnored private var reportTask: Task<Void, Never>?
    /// Bumped by `cancel()`: a `start()` that was still waiting for the core does not mark the recorder as recording.
    @ObservationIgnored private var epoch = 0

    public init() {
        let (stream, sink) = AsyncStream.makeStream(of: DictationCommand.self, bufferingPolicy: .unbounded)
        commands = sink
        let core = DictationRecorderCore(hub: hub)
        Task { await core.run(stream) }
        let wakeups = hub.wakeups
        reportTask = Task { [weak self] in
            for await _ in wakeups {
                guard let self else { return }
                self.applyReport()
            }
        }
    }

    /// A recorder released mid-recording (view gone, chat closed) still releases the microphone, the audio session
    /// and the temp file: the core cleans up when its command channel ends.
    isolated deinit {
        commands.finish()
        hub.finish()
    }

    public func start() async throws {
        guard !isRecording else { return }
        let started = epoch
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
            commands.yield(.start(reply))
        }
        guard epoch == started else { return }
        levels.input = 0
        elapsed = 0
        isRecording = true
    }

    public func stop() async throws -> RecordedAudio {
        let result = await withCheckedContinuation { (reply: CheckedContinuation<Result<RecordedAudio, DictationError>, Never>) in
            commands.yield(.stop(reply))
        }
        isRecording = false
        if levels.input != 0 { levels.input = 0 }
        if case .success(let audio) = result { elapsed = audio.duration.rounded(.down) }
        return try result.get()
    }

    public func cancel() {
        epoch += 1
        commands.yield(.cancel)
        isRecording = false
        if levels.input != 0 { levels.input = 0 }
        elapsed = 0
    }

    // MARK: Mirror

    private func applyReport() {
        guard isRecording else { return }
        let report = hub.snapshot()
        if report.endedByItself {
            isRecording = false
            if levels.input != 0 { levels.input = 0 }
            return
        }
        if levels.input != report.level { levels.input = report.level }
        let whole = report.elapsed.rounded(.down)
        if elapsed != whole { elapsed = whole }
    }
}
#endif
