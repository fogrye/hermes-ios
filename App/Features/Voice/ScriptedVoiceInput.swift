#if DEBUG
import Foundation
import HermesVoice
import Synchronization

/// UI-test voice input (`HERMES_UITEST_VOICE`): the user "says" each scripted line in order. Debug builds only.
///
/// Every time the conversation opens an utterance (it is listening), the microphone stays silent for 0.5 s, then carries
/// 0.6 s of a tone well above the speech threshold, then silence again (the endpointer ends the utterance); the
/// utterance's transcript is the next scripted line.
nonisolated final class ScriptedVoiceScript: Sendable {
    static let frameInterval = Duration.milliseconds(20)
    static let sampleRate = 16_000
    static let samplesPerFrame = 320
    /// 0.5 s of silence before the tone, 0.6 s of tone.
    static let leadFrames = 25
    static let toneFrames = 30
    /// About 0.3 on the level meter (rms of the quantised sample / 42, see `VoiceLevelMeter`).
    static let amplitude = 0.14

    private struct State {
        var consumed = 0
        var queued = 0
        var lead = 0
        var tone = 0
        var phase = 0.0
    }

    private let state = Mutex(State())
    private let lines: [String]

    init(lines: [String]) { self.lines = lines }

    /// An utterance was opened: schedules the next line's tone unless every line has one.
    func utteranceOpened() {
        let count = lines.count
        state.withLock { if $0.consumed + $0.queued < count { $0.queued += 1 } }
    }

    /// The transcript of the utterance that just ended; `""` once the script is used up.
    func nextLine() -> String {
        let lines = lines
        return state.withLock { state in
            guard state.consumed < lines.count else { return "" }
            defer { state.consumed += 1 }
            return lines[state.consumed]
        }
    }

    /// The next 20 ms of microphone: a tone while a line is "spoken", silence otherwise.
    func nextFrame() -> Data {
        state.withLock { state in
            var loud = false
            if state.tone > 0 {
                state.tone -= 1
                loud = true
            } else if state.lead > 0 {
                state.lead -= 1
                if state.lead == 0 { state.tone = Self.toneFrames }
            } else if state.queued > 0 {
                state.queued -= 1
                state.lead = Self.leadFrames
            }
            var samples = [Int16](repeating: 0, count: Self.samplesPerFrame)
            if loud {
                let step = 2 * Double.pi * 440 / Double(Self.sampleRate)
                for index in samples.indices {
                    samples[index] = Int16(sin(state.phase) * Self.amplitude * 32767)
                    state.phase += step
                }
            }
            return samples.withUnsafeBufferPointer { Data(buffer: $0) }
        }
    }
}

/// Plays through a real playback-only engine; the microphone is synthesised from the script.
@MainActor
final class ScriptedVoiceInput: VoiceAudio {
    private let script: ScriptedVoiceScript
    private let output = VoiceAudioEngine(playbackOnly: true)
    private let frames: AsyncStream<VoiceMicFrame>
    private let continuation: AsyncStream<VoiceMicFrame>.Continuation
    private var generator: Task<Void, Never>?

    init(script: ScriptedVoiceScript) {
        self.script = script
        (frames, continuation) = AsyncStream.makeStream(of: VoiceMicFrame.self)
    }

    var isPlaying: Bool { output.isPlaying }

    func start(duplex: VoiceDuplex) async throws {
        try await output.start(duplex: duplex)
        generator?.cancel()
        let script = script
        let continuation = continuation
        generator = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(for: ScriptedVoiceScript.frameInterval)
                continuation.yield(VoiceMicFrame(pcm: script.nextFrame(), sampleRate: ScriptedVoiceScript.sampleRate))
            }
        }
    }

    func stop() {
        generator?.cancel()
        generator = nil
        output.stop()
    }

    func microphone() -> AsyncStream<VoiceMicFrame> { frames }
    func events() -> AsyncStream<VoiceAudioEvent> { output.events() }
    func play(_ pcm: Data, sampleRate: Double) { output.play(pcm, sampleRate: sampleRate) }
    func drained() async { await output.drained() }
    func stopPlayback() { output.stopPlayback() }
    func setInputMuted(_ muted: Bool) {}
    func resume() throws { try output.resume() }
}

/// Utterances that answer with the script's lines in order.
nonisolated final class ScriptedVoiceRecognizer: VoiceRecognizing {
    private let script: ScriptedVoiceScript

    init(script: ScriptedVoiceScript) { self.script = script }

    func prepare() async {}

    func begin(sampleRate: Int) async throws -> any VoiceUtterance {
        script.utteranceOpened()
        return ScriptedUtterance(script: script)
    }
}

nonisolated private final class ScriptedUtterance: VoiceUtterance {
    private let script: ScriptedVoiceScript

    init(script: ScriptedVoiceScript) { self.script = script }

    func partials() -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func append(_ pcm: Data) async {}
    func finish() async throws -> String { script.nextLine() }
    func cancel() async {}
}
#endif
