import AVFAudio
import Foundation

/// On-device speech: `AVSpeechSynthesizer` rendered to PCM so it plays through the same engine as server speech.
public final class SystemSpeech: VoiceSpeaking {
    private let language: String
    private let tuning: VoiceTuning

    public init(locale: Locale, tuning: VoiceTuning = .standard) {
        language = locale.identifier(.bcp47)
        self.tuning = tuning
    }

    public func prepare() async {}

    public func begin() async -> any VoiceSpeechSession {
        let synthesizer = await SystemSpeechSynthesizer()
        return SystemSpeechSession(synthesizer: synthesizer, language: language, tuning: tuning)
    }
}

/// Tells whether an utterance produced any audio; written on the synthesizer's callback queue.
private final class SpeechProbe: @unchecked Sendable { // guarded by `lock`
    private let lock = NSLock()
    private var produced = false

    func mark() {
        lock.lock()
        produced = true
        lock.unlock()
    }

    var didProduce: Bool {
        lock.lock()
        defer { lock.unlock() }
        return produced
    }
}

/// `AVSpeechSynthesizer` is driven from the main actor; its buffer callbacks arrive on an arbitrary queue.
@MainActor
final class SystemSpeechSynthesizer {
    private let synthesizer = AVSpeechSynthesizer()

    /// `onAudio` gets s16le mono per buffer; `onDone` runs after the last buffer with whether any audio was produced.
    func speak(
        _ text: String,
        language: String,
        onAudio: @escaping @Sendable (Data, Double) -> Void,
        onDone: @escaping @Sendable (Bool) -> Void
    ) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        let probe = SpeechProbe()
        synthesizer.write(utterance) { @Sendable buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                onDone(probe.didProduce)
            } else if let data = PCMBufferConversion.monoS16LE(pcm) {
                probe.mark()
                onAudio(data, pcm.format.sampleRate)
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
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let continuation: AsyncStream<VoiceSpeechEvent>.Continuation
    private var sentences: IncrementalSpeechSentenceBuffer
    private var pending: [String] = []
    private var isSpeaking = false
    private var isFinishing = false
    private var isEnded = false
    private var gotAudio = false

    init(synthesizer: SystemSpeechSynthesizer, language: String, tuning: VoiceTuning) {
        self.synthesizer = synthesizer
        self.language = language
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
        await synthesizer.speak(next, language: language, onAudio: { pcm, rate in
            output.yield(.audio(pcm: pcm, sampleRate: rate))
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
