import Foundation
import HermesCore
import Synchronization
@testable import HermesVoice

struct StreamFakeError: Error {}

/// A scripted socket: `inbox` frames are delivered in order, `reactions` answer each text frame the client sends.
final class StreamFakeSocket: VoiceSocket {
    private struct State {
        var queue: [Result<VoiceSocketMessage, any Error>] = []
        var waiter: CheckedContinuation<VoiceSocketMessage, any Error>?
        var texts: [String] = []
        var datas: [Data] = []
        var closed = false
    }

    private let state = Mutex(State())
    private let reactions: @Sendable (String) -> [Result<VoiceSocketMessage, any Error>]
    private let sendFailure: (any Error)?

    init(
        inbox: [Result<VoiceSocketMessage, any Error>] = [],
        sendFailure: (any Error)? = nil,
        reactions: @escaping @Sendable (String) -> [Result<VoiceSocketMessage, any Error>] = { _ in [] }
    ) {
        self.reactions = reactions
        self.sendFailure = sendFailure
        state.withLock { $0.queue = inbox }
    }

    var sentTexts: [String] { state.withLock { $0.texts } }
    var sentData: [Data] { state.withLock { $0.datas } }
    var isClosed: Bool { state.withLock { $0.closed } }

    func push(_ result: Result<VoiceSocketMessage, any Error>) {
        let waiter = state.withLock { state -> CheckedContinuation<VoiceSocketMessage, any Error>? in
            guard let waiter = state.waiter else {
                state.queue.append(result)
                return nil
            }
            state.waiter = nil
            return waiter
        }
        waiter?.resume(with: result)
    }

    func send(text: String) async throws {
        if let sendFailure { throw sendFailure }
        state.withLock { $0.texts.append(text) }
        for reaction in reactions(text) { push(reaction) }
    }

    func send(data: Data) async throws {
        if let sendFailure { throw sendFailure }
        state.withLock { $0.datas.append(data) }
    }

    func receive() async throws -> VoiceSocketMessage {
        try await withCheckedThrowingContinuation { continuation in
            let ready = state.withLock { state -> Result<VoiceSocketMessage, any Error>? in
                if !state.queue.isEmpty { return state.queue.removeFirst() }
                if state.closed { return .failure(VoiceSocketError.closed) }
                state.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    func close() {
        let waiter = state.withLock { state -> CheckedContinuation<VoiceSocketMessage, any Error>? in
            state.closed = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(throwing: VoiceSocketError.closed)
    }
}

func streamText(_ json: String) -> Result<VoiceSocketMessage, any Error> { .success(.text(json)) }
func streamData(_ count: Int) -> Result<VoiceSocketMessage, any Error> { .success(.data(Data(repeating: 1, count: count))) }

final class StreamFakeSockets: VoiceSocketConnecting {
    private let state = Mutex<[StreamFakeSocket]>([])
    private let make: @Sendable (Int) -> StreamFakeSocket

    init(make: @escaping @Sendable (Int) -> StreamFakeSocket) {
        self.make = make
    }

    var sockets: [StreamFakeSocket] { state.withLock { $0 } }

    func connect(_ request: URLRequest) -> any VoiceSocket {
        let index = state.withLock { $0.count }
        let socket = make(index)
        state.withLock { $0.append(socket) }
        return socket
    }
}

final class StreamFakeService: VoiceServicing {
    private struct State {
        var leases: [String] = []
        var spoken: [String] = []
    }

    private let state = Mutex(State())
    private let requestError: (any Error)?
    private let speakAudio: @Sendable (String) throws -> SpokenAudio

    init(
        requestError: (any Error)? = nil,
        speakAudio: @escaping @Sendable (String) throws -> SpokenAudio = { _ in SpokenAudio(data: Data([1, 2]), mimeType: "audio/wav") }
    ) {
        self.requestError = requestError
        self.speakAudio = speakAudio
    }

    var leases: [String] { state.withLock { $0.leases } }
    var spoken: [String] { state.withLock { $0.spoken } }

    func voiceSocketRequest(_ kind: VoiceSocketKind, profile: String?) async throws -> URLRequest {
        if let requestError { throw requestError }
        return URLRequest(url: URL(filePath: kind.rawValue))
    }

    func speak(text: String, profile: String?) async throws -> SpokenAudio {
        state.withLock { $0.spoken.append(text) }
        return try speakAudio(text)
    }

    func setSpeechLease(_ lease: String, active: Bool, profile: String?) async throws {
        state.withLock { $0.leases.append("speech:\(lease):\(active)") }
    }

    func setTranscriptionLease(_ lease: String, active: Bool, profile: String?) async throws {
        state.withLock { $0.leases.append("stt:\(lease):\(active)") }
    }

    func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus {
        VoiceLiveStatus(mode: .chained, available: false, reason: nil, model: "", voice: "")
    }

    func createVoiceLiveSession(sdpOffer: String, history: [VoiceLiveHistoryMessage], profile: String?) async throws -> VoiceLiveAnswer {
        throw StreamFakeError()
    }

    func createGeminiLiveSession(_ request: GeminiLiveSessionRequest, profile: String?) async throws -> GeminiLiveGrant {
        throw StreamFakeError()
    }

    func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases { .builtIn }
}

/// Reads a speech session's events until it ends, as comparable strings.
func streamCollect(_ session: any VoiceSpeechSession) async -> [String] {
    var events: [String] = []
    for await event in session.output() {
        switch event {
        case .audio(let pcm, let rate): events.append("audio:\(pcm.count)@\(Int(rate))")
        case .finished: events.append("finished")
        case .failed(let before): events.append("failed:\(before)")
        }
    }
    return events
}

/// A sleeper that never returns until cancelled (the production sleeper with a huge duration).
let streamForever: VoiceSleep = { _ in try await Task.sleep(for: .seconds(100_000)) }
/// A sleeper that returns at once.
let streamInstant: VoiceSleep = { _ in }
