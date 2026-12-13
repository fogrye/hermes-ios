import Foundation
import HermesCore
import Synchronization

/// Speaks sentence by sentence through `POST /api/audio/speak`: the fallback when the speak stream isn't available.
public final class ServerSentenceSpeech: VoiceSpeaking {
    public typealias Decode = @Sendable (SpokenAudio) throws -> (pcm: Data, sampleRate: Double)

    private let service: any VoiceServicing
    private let profile: String?
    private let decode: Decode
    private let tuning: VoiceTuning

    public init(
        service: any VoiceServicing,
        profile: String?,
        decode: @escaping @Sendable (SpokenAudio) throws -> (pcm: Data, sampleRate: Double),
        tuning: VoiceTuning = .standard
    ) {
        self.service = service
        self.profile = profile
        self.decode = decode
        self.tuning = tuning
    }

    public func prepare() async {}

    public func begin() async -> any VoiceSpeechSession {
        let session = SentenceSpeechSession(service: service, profile: profile, decode: decode, tuning: tuning)
        session.startWorker()
        return session
    }
}

final class SentenceSpeechSession: VoiceSpeechSession {
    private struct State {
        var buffer: IncrementalSpeechSentenceBuffer
        var worker: Task<Void, Never>?
        var closed = false
    }

    private let service: any VoiceServicing
    private let profile: String?
    private let decode: ServerSentenceSpeech.Decode
    private let state: Mutex<State>
    private let sentences: AsyncStream<String>
    private let sentenceSink: AsyncStream<String>.Continuation
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let continuation: AsyncStream<VoiceSpeechEvent>.Continuation

    init(service: any VoiceServicing, profile: String?, decode: @escaping ServerSentenceSpeech.Decode, tuning: VoiceTuning) {
        self.service = service
        self.profile = profile
        self.decode = decode
        state = Mutex(State(buffer: IncrementalSpeechSentenceBuffer(tuning: tuning)))
        let input = AsyncStream<String>.makeStream()
        sentences = input.stream
        sentenceSink = input.continuation
        let output = AsyncStream<VoiceSpeechEvent>.makeStream()
        stream = output.stream
        continuation = output.continuation
    }

    func output() -> AsyncStream<VoiceSpeechEvent> { stream }

    func startWorker() {
        let worker = Task { [self] in await work() }
        state.withLock { $0.worker = worker }
    }

    func append(_ text: String) async {
        let ready = state.withLock { state in state.closed ? [] : state.buffer.append(text) }
        for sentence in ready { sentenceSink.yield(sentence) }
    }

    func finish() async {
        let rest = state.withLock { state -> [String] in
            guard !state.closed else { return [] }
            state.closed = true
            return state.buffer.flush()
        }
        for sentence in rest { sentenceSink.yield(sentence) }
        sentenceSink.finish()
    }

    func stop() async {
        let worker = state.withLock { state -> Task<Void, Never>? in
            state.closed = true
            return state.worker
        }
        sentenceSink.finish()
        worker?.cancel()
        continuation.finish()
    }

    private func work() async {
        var gotAudio = false
        for await raw in sentences {
            if Task.isCancelled { return }
            let text = SpeechText.sanitize(raw)
            guard !text.isEmpty else { continue }
            do {
                let spoken = try await service.speak(text: text, profile: profile)
                let decoded = try decode(spoken)
                if Task.isCancelled { return }
                gotAudio = true
                continuation.yield(.audio(pcm: decoded.pcm, sampleRate: decoded.sampleRate))
            } catch {
                if !Task.isCancelled { continuation.yield(.failed(beforeAudio: !gotAudio)) }
                continuation.finish()
                return
            }
        }
        if !Task.isCancelled { continuation.yield(.finished) }
        continuation.finish()
    }
}
