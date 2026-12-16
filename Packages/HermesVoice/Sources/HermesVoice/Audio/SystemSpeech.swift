import AVFAudio
import Foundation

/// On-device speech: `AVSpeechSynthesizer` rendered to PCM so it plays through the same engine as server speech.
public final class SystemSpeech: VoiceSpeaking {
    private let language: String
    private let voiceIdentifier: String?
    private let rate: Float?
    private let tuning: VoiceTuning

    /// - Parameters:
    ///   - voiceIdentifier: an `AVSpeechSynthesisVoice` identifier (`availableVoices(language:)`); `nil`, or a voice that is
    ///     not on the device, speaks with the system voice of `locale`.
    ///   - rate: `AVSpeechUtterance.rate` (`AVSpeechUtteranceMinimumSpeechRate…MaximumSpeechRate`); `nil` is the default rate.
    public init(locale: Locale, voiceIdentifier: String? = nil, rate: Float? = nil, tuning: VoiceTuning = .standard) {
        language = locale.identifier(.bcp47)
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
        self.tuning = tuning
    }

    public func prepare() async {}

    public func begin() async -> any VoiceSpeechSession {
        let synthesizer = SystemSpeechSynthesizer(tuning: tuning)
        return SystemSpeechSession(
            synthesizer: synthesizer, language: language, voiceIdentifier: voiceIdentifier, rate: rate, tuning: tuning
        )
    }

    /// The voices installed on this device that speak `language` (a BCP-47 tag or just its language code), by name.
    public static func availableVoices(language: String) -> [(identifier: String, name: String)] {
        let code = language.split(separator: "-").first.map { $0.lowercased() } ?? language.lowercased()
        var seen = Set<String>()
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.split(separator: "-").first?.lowercased() == code }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { seen.insert($0.name).inserted ? (identifier: $0.identifier, name: $0.name) : nil }
    }
}

/// Tells whether an utterance produced any audio, and merges the synthesizer's tiny buffers into chunks worth a main-actor
/// turn. Written on the synthesizer's callback queue.
private final class SpeechCallbackState: @unchecked Sendable { // guarded by `lock`
    private let lock = NSLock()
    private let minimumSeconds: Double
    private var produced = false
    private var pending = Data()
    private var pendingRate = 0.0

    init(minimum: Duration) {
        minimumSeconds = Double(minimum.components.seconds) + Double(minimum.components.attoseconds) / 1e18
    }

    var didProduce: Bool {
        lock.lock()
        defer { lock.unlock() }
        return produced
    }

    /// The chunks that became ready with this buffer (a change of rate completes the pending one first).
    func add(_ data: Data, rate: Double) -> [(pcm: Data, rate: Double)] {
        lock.lock()
        defer { lock.unlock() }
        produced = true
        var ready: [(pcm: Data, rate: Double)] = []
        if !pending.isEmpty, pendingRate != rate {
            ready.append((pending, pendingRate))
            pending = Data()
        }
        pendingRate = rate
        pending.append(data)
        if Double(pending.count) >= rate * 2 * minimumSeconds {
            ready.append((pending, rate))
            pending = Data()
        }
        return ready
    }

    /// What is still pending at the end of the utterance.
    func flush() -> (pcm: Data, rate: Double)? {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else { return nil }
        defer { pending = Data() }
        return (pending, pendingRate)
    }
}

/// `AVSpeechSynthesizer` on a queue of its own: starting an utterance loads the voice and can take tens of milliseconds,
/// which the main actor must not wait for. Its buffer callbacks arrive on an arbitrary queue.
actor SystemSpeechSynthesizer {
    nonisolated private let queue = DispatchSerialQueue(label: "xyz.kuvshynov.hermes.system-speech", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let synthesizer = AVSpeechSynthesizer()
    private let tuning: VoiceTuning

    init(tuning: VoiceTuning) {
        self.tuning = tuning
    }

    /// `onAudio` gets s16le mono in chunks of at least `tuning.speechChunkMinimum`; `onDone` runs after the last buffer
    /// (the rest is flushed first) with whether any audio was produced.
    func speak(
        _ text: String,
        language: String,
        voiceIdentifier: String?,
        rate: Float?,
        onAudio: @escaping @Sendable (Data, Double) -> Void,
        onDone: @escaping @Sendable (Bool) -> Void
    ) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? AVSpeechSynthesisVoice(language: language)
        if let rate { utterance.rate = rate }
        let state = SpeechCallbackState(minimum: tuning.speechChunkMinimum)
        let queue = queue
        // The synthesizer delivers its buffers on the main queue: hand each one to this actor's queue at once (in order) and
        // convert, merge and forward them there.
        synthesizer.write(utterance) { @Sendable buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            let handoff = SpeechBufferHandoff(pcm)
            queue.async {
                let pcm = handoff.buffer
                if pcm.frameLength == 0 {
                    if let rest = state.flush() { onAudio(rest.pcm, rest.rate) }
                    onDone(state.didProduce)
                } else if let data = PCMBufferConversion.monoS16LE(pcm) {
                    for chunk in state.add(data, rate: pcm.format.sampleRate) { onAudio(chunk.pcm, chunk.rate) }
                }
            }
        }
    }

    func stop() {
        _ = synthesizer.stopSpeaking(at: .immediate)
    }
}

/// One spoken reply: sentences are cut from the incremental text, sanitized and synthesized one after another.
actor SystemSpeechSession: VoiceSpeechSession {
    private let synthesizer: SystemSpeechSynthesizer
    private let language: String
    private let voiceIdentifier: String?
    private let rate: Float?
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let continuation: AsyncStream<VoiceSpeechEvent>.Continuation
    private var sentences: IncrementalSpeechSentenceBuffer
    private var pending: [String] = []
    private var isSpeaking = false
    private var isFinishing = false
    private var isEnded = false
    private var gotAudio = false

    init(synthesizer: SystemSpeechSynthesizer, language: String, voiceIdentifier: String?, rate: Float?, tuning: VoiceTuning) {
        self.synthesizer = synthesizer
        self.language = language
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
        sentences = IncrementalSpeechSentenceBuffer(tuning: tuning)
        (stream, continuation) = AsyncStream<VoiceSpeechEvent>.makeStream()
    }

    nonisolated func output() -> AsyncStream<VoiceSpeechEvent> { stream }

    func append(_ text: String) async {
        guard !isEnded, !isFinishing else { return }
        enqueue(sentences.append(text))
        await pump()
    }

    func finish() async {
        guard !isEnded, !isFinishing else { return }
        isFinishing = true
        enqueue(sentences.flush())
        await pump()
    }

    func stop() async {
        guard !isEnded else { return }
        pending.removeAll()
        isEnded = true
        continuation.finish()
        await synthesizer.stop()
    }

    private func enqueue(_ raw: [String]) {
        for sentence in raw {
            let clean = SpeechText.sanitize(sentence)
            if !clean.isEmpty { pending.append(clean) }
        }
    }

    private func pump() async {
        guard !isEnded, !isSpeaking else { return }
        guard !pending.isEmpty else {
            if isFinishing { complete(.finished) }
            return
        }
        let next = pending.removeFirst()
        isSpeaking = true
        let output = continuation
        await synthesizer.speak(next, language: language, voiceIdentifier: voiceIdentifier, rate: rate, onAudio: { pcm, sampleRate in
            output.yield(.audio(pcm: pcm, sampleRate: sampleRate))
        }, onDone: { [weak self] produced in
            Task { await self?.utteranceDone(produced: produced) }
        })
    }

    private func utteranceDone(produced: Bool) async {
        guard isSpeaking else { return }
        isSpeaking = false
        gotAudio = gotAudio || produced
        if !produced, !gotAudio {
            pending.removeAll()
            complete(.failed(beforeAudio: true))
            await synthesizer.stop()
            return
        }
        await pump()
    }

    private func complete(_ event: VoiceSpeechEvent) {
        guard !isEnded else { return }
        isEnded = true
        continuation.yield(event)
        continuation.finish()
    }
}

/// Carries a synthesizer buffer from its callback to our queue.
private struct SpeechBufferHandoff: @unchecked Sendable { // the synthesizer gives each buffer away and never touches it again
    let buffer: AVAudioPCMBuffer

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }
}
