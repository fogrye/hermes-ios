#if DEBUG
import Foundation
import HermesCore
import HermesVoice
import Synchronization

/// UI-test voice input (`HERMES_UITEST_VOICE`): the user "says" each scripted line in order. Debug builds only.
///
/// Every time the conversation opens an utterance (it is listening), the microphone stays silent for 0.5 s, then carries
/// 0.6 s of a tone well above the speech threshold, then silence again (the endpointer ends the utterance); the
/// utterance's transcript is the next scripted line, and its words appear as live partials while the tone plays.
///
/// A line may start with markers (any order, then the text):
/// - `@lead<seconds>:` the silence before the line is spoken (default 0.5 s), e.g. `@lead4:` to leave time to press Mute.
/// - `@tone<seconds>:` how long the line is spoken (default 0.6 s; after `@barge:` for a barge-in), e.g. `@tone6:` to leave time
///   to tap "Send now" while the words are on screen.
/// - `@barge:` the line is spoken over the reply: it is not scheduled when the conversation starts listening but 1.5 s
///   after the reply's audio starts playing, as a 1 s tone (a user talking over the assistant).
nonisolated final class ScriptedVoiceScript: Sendable {
    static let frameInterval = Duration.milliseconds(20)
    static let sampleRate = 16_000
    static let samplesPerFrame = 320
    /// 0.5 s of silence before the tone, 0.6 s of tone.
    static let leadFrames = 25
    static let toneFrames = 30
    /// A barge-in line: 1.5 s after the reply starts, 1 s of tone.
    static let bargeLeadFrames = 75
    static let bargeToneFrames = 50
    /// About 0.3 on the level meter (rms of the quantised sample / 42, see `VoiceLevelMeter`).
    static let amplitude = 0.14
    /// Anything shorter than the 0.16 s thinking blip plus margin is not the reply (24 kHz s16le mono).
    static let replyChunkBytes = 9_000

    private struct Line {
        var text: String
        var lead = ScriptedVoiceScript.leadFrames
        var tone = ScriptedVoiceScript.toneFrames
        var isBarge = false

        init(_ raw: String) {
            var rest = Substring(raw)
            while rest.hasPrefix("@"), let colon = rest.firstIndex(of: ":") {
                let marker = rest[rest.index(after: rest.startIndex)..<colon]
                if marker == "barge" {
                    isBarge = true
                    lead = ScriptedVoiceScript.bargeLeadFrames
                    tone = ScriptedVoiceScript.bargeToneFrames
                } else if marker.hasPrefix("lead"), let seconds = Double(marker.dropFirst(4)) {
                    lead = max(1, Int(seconds * 50))
                } else if marker.hasPrefix("tone"), let seconds = Double(marker.dropFirst(4)) {
                    tone = max(1, Int(seconds * 50))
                } else {
                    break
                }
                rest = rest[rest.index(after: colon)...]
            }
            text = String(rest)
        }
    }

    private struct State {
        var consumed = 0
        /// Tones waiting to start, in line order.
        var queue: [(lead: Int, tone: Int)] = []
        var lead = 0
        var tone = 0
        var toneLength = 0
        /// The line at `consumed` is being (or has been) spoken.
        var started = false
        /// The next `utteranceOpened` belongs to a barge-in capture: the barge tone already covers it.
        var skipOpen = false
        var phase = 0.0

        var isActive: Bool { lead > 0 || tone > 0 }
        var scheduled: Int { consumed + queue.count + (isActive ? 1 : 0) }
    }

    private let state = Mutex(State())
    private let lines: [Line]

    init(lines: [String]) { self.lines = lines.map(Line.init) }

    /// An utterance was opened: schedules the next line's tone unless every line has one (or the next one is a barge-in).
    func utteranceOpened() {
        state.withLock { state in
            if state.skipOpen {
                state.skipOpen = false
                return
            }
            let next = state.scheduled
            guard next < lines.count, !lines[next].isBarge else { return }
            state.queue.append((lines[next].lead, lines[next].tone))
        }
    }

    /// The reply's audio started playing: a barge-in line that is next in the script is spoken over it.
    func playbackStarted() {
        state.withLock { state in
            let next = state.scheduled
            guard next < lines.count, lines[next].isBarge else { return }
            state.queue.append((lines[next].lead, lines[next].tone))
            state.skipOpen = true
        }
    }

    /// The transcript of the utterance that just ended; `""` once the script is used up.
    func nextLine() -> String {
        state.withLock { state in
            guard state.consumed < lines.count else { return "" }
            defer {
                state.consumed += 1
                state.started = false
            }
            return lines[state.consumed].text
        }
    }

    /// The words of the line being spoken so far (all of them once its tone is over), `""` before it is spoken.
    func partial() -> String {
        state.withLock { state in
            guard state.started, state.consumed < lines.count else { return "" }
            let words = lines[state.consumed].text.split(separator: " ")
            let spoken = state.tone == 0 ? 1 : 1 - Double(state.tone) / Double(max(1, state.toneLength))
            return words.prefix(max(1, Int((Double(words.count) * spoken).rounded(.up)))).joined(separator: " ")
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
                if state.lead == 0 {
                    state.tone = state.toneLength
                    state.started = true
                }
            } else if !state.queue.isEmpty {
                let next = state.queue.removeFirst()
                state.lead = next.lead
                state.toneLength = next.tone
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
    /// Plays through a playback-only engine; `HERMES_UITEST_VOICE_FULL_DUPLEX=1` uses the real conversation engine
    /// (voice processing, microphone tap) so its main-thread cost can be profiled on a simulator.
    private let output = VoiceAudioEngine(playbackOnly: ProcessInfo.processInfo.environment["HERMES_UITEST_VOICE_FULL_DUPLEX"] != "1")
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

    func play(_ pcm: Data, sampleRate: Double) {
        // The thinking blips (0.16 s) go through here too; a barge-in line is spoken over the reply's own audio.
        if pcm.count >= ScriptedVoiceScript.replyChunkBytes { script.playbackStarted() }
        output.play(pcm, sampleRate: sampleRate)
    }

    func setLevels(_ levels: VoiceLevels?) { output.setLevels(levels) }

    func drained() async { await output.drained() }
    func stopPlayback() { output.stopPlayback() }
    func setInputMuted(_ muted: Bool) {}
    func resume() async throws { try await output.resume() }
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

nonisolated private final class UtteranceEnd: Sendable {
    let flag = Mutex(false)
}

nonisolated private final class ScriptedUtterance: VoiceUtterance {
    private let script: ScriptedVoiceScript
    private let ended = UtteranceEnd()

    init(script: ScriptedVoiceScript) { self.script = script }

    /// The line's words as it is spoken (the live caption).
    func partials() -> AsyncStream<String> {
        let script = script
        let ended = ended
        return AsyncStream { continuation in
            let task = Task {
                var last = ""
                while !Task.isCancelled, !ended.flag.withLock({ $0 }) {
                    let text = script.partial()
                    if text != last, !text.isEmpty {
                        last = text
                        continuation.yield(text)
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func append(_ pcm: Data) async {}

    func finish() async throws -> String {
        ended.flag.withLock { $0 = true }
        return script.nextLine()
    }

    func cancel() async { ended.flag.withLock { $0 = true } }
}
#endif
