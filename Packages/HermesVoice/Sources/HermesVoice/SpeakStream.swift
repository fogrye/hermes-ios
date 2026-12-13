import Foundation
import HermesCore
import Synchronization

/// One decoded JSON text frame of the audio sockets.
struct VoiceFrame {
    let fields: [String: Any]

    init?(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        fields = object
    }

    var type: String? { fields["type"] as? String }
    var message: String? { fields["message"] as? String }
    var transcript: String? { fields["transcript"] as? String }
    var text: String? { fields["text"] as? String }
    var sampleRate: Double? { (fields["sample_rate"] as? NSNumber)?.doubleValue }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }
}

/// Speaks through `WS /api/audio/speak-stream`: reply text goes in as it streams, raw s16le PCM comes back.
public final class ServerStreamSpeech: VoiceSpeaking {
    private let service: any VoiceServicing
    private let sockets: any VoiceSocketConnecting
    private let profile: String?
    private let tuning: VoiceTuning

    public init(
        service: any VoiceServicing,
        sockets: any VoiceSocketConnecting,
        profile: String?,
        tuning: VoiceTuning = .standard
    ) {
        self.service = service
        self.sockets = sockets
        self.profile = profile
        self.tuning = tuning
    }

    public func prepare() async {
        try? await service.setSpeechLease("ios:conversation", active: true, profile: profile)
    }

    public func begin() async -> any VoiceSpeechSession {
        let socket: (any VoiceSocket)?
        do {
            let request = try await service.voiceSocketRequest(.speak, profile: profile)
            socket = sockets.connect(request)
        } catch {
            socket = nil
        }
        let session = StreamSpeechSession(socket: socket, defaultRate: tuning.defaultSpeechSampleRate)
        session.startReading()
        return session
    }
}

final class StreamSpeechSession: VoiceSpeechSession {
    private struct State {
        var gotAudio = false
        var stopped = false
        var reader: Task<Void, Never>?
    }

    private let socket: (any VoiceSocket)?
    private let defaultRate: Double
    private let state = Mutex(State())
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let continuation: AsyncStream<VoiceSpeechEvent>.Continuation

    init(socket: (any VoiceSocket)?, defaultRate: Double) {
        self.socket = socket
        self.defaultRate = defaultRate
        let channel = AsyncStream<VoiceSpeechEvent>.makeStream()
        stream = channel.stream
        continuation = channel.continuation
    }

    func output() -> AsyncStream<VoiceSpeechEvent> { stream }

    func startReading() {
        guard socket != nil else {
            continuation.yield(.failed(beforeAudio: true))
            continuation.finish()
            return
        }
        let reader = Task { [self] in await read() }
        state.withLock { $0.reader = reader }
    }

    func append(_ text: String) async {
        guard !text.isEmpty else { return }
        await send(VoiceFrame.json(["text": text]))
    }

    func finish() async {
        await send(VoiceFrame.json(["done": true]))
    }

    func stop() async {
        let reader = state.withLock { state -> Task<Void, Never>? in
            guard !state.stopped else { return nil }
            state.stopped = true
            return state.reader
        }
        if let socket, reader != nil {
            try? await socket.send(text: VoiceFrame.json(["stop": true]))
            socket.close()
        }
        reader?.cancel()
        continuation.finish()
    }

    private func send(_ frame: String) async {
        guard !state.withLock({ $0.stopped }), let socket else { return }
        try? await socket.send(text: frame)
    }

    private func read() async {
        guard let socket else { return }
        var rate = defaultRate
        var carry = PCMByteCarry()
        while !Task.isCancelled {
            let message: VoiceSocketMessage
            do {
                message = try await socket.receive()
            } catch {
                fail(socket)
                return
            }
            switch message {
            case .data(let data):
                let pcm = carry.align(data)
                guard !pcm.isEmpty else { continue }
                state.withLock { $0.gotAudio = true }
                continuation.yield(.audio(pcm: pcm, sampleRate: rate))
            case .text(let text):
                switch VoiceFrame(text)?.type {
                case "start":
                    if let announced = VoiceFrame(text)?.sampleRate, announced > 0 { rate = announced }
                case "end":
                    end(socket, event: .finished)
                    return
                case "fallback":
                    end(socket, event: .failed(beforeAudio: true))
                    return
                default:
                    continue
                }
            }
        }
    }

    private func fail(_ socket: any VoiceSocket) {
        let (stopped, gotAudio) = state.withLock { ($0.stopped, $0.gotAudio) }
        if !stopped { end(socket, event: .failed(beforeAudio: !gotAudio)) }
    }

    private func end(_ socket: any VoiceSocket, event: VoiceSpeechEvent) {
        continuation.yield(event)
        continuation.finish()
        socket.close()
    }
}
