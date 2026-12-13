import Foundation
import HermesCore
import Synchronization

/// Uploads one WAV to `POST /api/audio/transcribe` (the caller binds the profile and `audio/wav`).
public typealias VoiceUpload = @Sendable (_ wav: Data) async throws -> String

// MARK: - Server recognizer

/// Live recognition through `WS /api/audio/transcribe-stream`, with the upload as the safety net.
public final class ServerRecognizer: VoiceRecognizing {
    private let service: any VoiceServicing
    private let sockets: any VoiceSocketConnecting
    private let profile: String?
    private let upload: VoiceUpload
    private let tuning: VoiceTuning
    private let sleep: VoiceSleep
    private let socketUnusable = Atomic<Bool>(false)
    private let lease = "ios:voice-input:\(UUID().uuidString)"

    public init(
        service: any VoiceServicing,
        sockets: any VoiceSocketConnecting,
        profile: String?,
        upload: @escaping VoiceUpload,
        tuning: VoiceTuning = .standard,
        sleep: @escaping VoiceSleep = ContinuousClock.voiceSleep
    ) {
        self.service = service
        self.sockets = sockets
        self.profile = profile
        self.upload = upload
        self.tuning = tuning
        self.sleep = sleep
    }

    public func prepare() async {
        try? await service.setTranscriptionLease(lease, active: true, profile: profile)
    }

    public func begin(sampleRate: Int) async throws -> any VoiceUtterance {
        var socket: (any VoiceSocket)?
        if !socketUnusable.load(ordering: .relaxed),
           let request = try? await service.voiceSocketRequest(.transcribe, profile: profile) {
            socket = sockets.connect(request)
        }
        let utterance = ServerUtterance(
            socket: socket,
            sampleRate: sampleRate,
            upload: upload,
            tuning: tuning,
            sleep: sleep,
            onSocketUnusable: { [weak self] in self?.socketUnusable.store(true, ordering: .relaxed) }
        )
        await utterance.open()
        return utterance
    }
}

/// How the streaming socket ended an utterance.
enum ServerUtteranceOutcome: Sendable {
    case final(String)
    case failed(socketUnusable: Bool)
    case timedOut
}

actor ServerUtterance: VoiceUtterance {
    private var socket: (any VoiceSocket)?
    private let sampleRate: Int
    private let upload: VoiceUpload
    private let finalWait: Duration
    private let maxBytes: Int
    private let sleep: VoiceSleep
    private let onSocketUnusable: @Sendable () -> Void
    private var kept = Data()
    private var reader: Task<Void, Never>?
    nonisolated private let partialStream: AsyncStream<String>
    nonisolated private let partialSink: AsyncStream<String>.Continuation
    nonisolated private let outcomes: AsyncStream<ServerUtteranceOutcome>
    nonisolated private let outcomeSink: AsyncStream<ServerUtteranceOutcome>.Continuation

    init(
        socket: (any VoiceSocket)?,
        sampleRate: Int,
        upload: @escaping VoiceUpload,
        tuning: VoiceTuning,
        sleep: @escaping VoiceSleep,
        onSocketUnusable: @escaping @Sendable () -> Void
    ) {
        self.socket = socket
        self.sampleRate = sampleRate
        self.upload = upload
        finalWait = tuning.finalWait
        maxBytes = sampleRate * 2 * Int(tuning.keptAudio.components.seconds)
        self.sleep = sleep
        self.onSocketUnusable = onSocketUnusable
        let partials = AsyncStream<String>.makeStream()
        partialStream = partials.stream
        partialSink = partials.continuation
        let results = AsyncStream<ServerUtteranceOutcome>.makeStream()
        outcomes = results.stream
        outcomeSink = results.continuation
    }

    /// Sends the sample rate and starts reading; a socket that fails here is dropped (the upload covers the utterance).
    func open() async {
        guard let socket else { return }
        do {
            try await socket.send(text: VoiceFrame.json(["sample_rate": sampleRate]))
        } catch {
            drop(socketUnusable: error as? VoiceSocketError == .refused)
            return
        }
        let sink = (partialSink, outcomeSink, onSocketUnusable)
        reader = Task { await Self.read(socket, partials: sink.0, outcomes: sink.1, onUnusable: sink.2) }
    }

    nonisolated func partials() -> AsyncStream<String> { partialStream }

    func append(_ pcm: Data) async {
        kept.append(pcm)
        if kept.count > maxBytes { kept.removeFirst(kept.count - maxBytes) }
        guard let socket else { return }
        do {
            try await socket.send(data: pcm)
        } catch {
            drop(socketUnusable: error as? VoiceSocketError == .refused)
        }
    }

    func finish() async throws -> String {
        defer { teardown() }
        if let socket {
            do {
                try await socket.send(text: VoiceFrame.json(["eos": true]))
                if case .final(let transcript) = await awaitOutcome() {
                    return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } catch {
                drop(socketUnusable: error as? VoiceSocketError == .refused)
            }
        }
        return try await uploadKept()
    }

    func cancel() async {
        teardown()
    }

    private func drop(socketUnusable: Bool) {
        socket?.close()
        socket = nil
        if socketUnusable { onSocketUnusable() }
    }

    private func teardown() {
        socket?.close()
        reader?.cancel()
        partialSink.finish()
        outcomeSink.finish()
    }

    private func awaitOutcome() async -> ServerUtteranceOutcome? {
        let outcomes = outcomes
        let wait = finalWait
        let sleep = sleep
        return await withTaskGroup(of: ServerUtteranceOutcome?.self) { group in
            group.addTask {
                for await outcome in outcomes { return outcome }
                return nil
            }
            group.addTask {
                try? await sleep(wait)
                return .timedOut
            }
            let first = await group.next()
            group.cancelAll()
            guard case .some(let outcome) = first else { return nil }
            return outcome
        }
    }

    private func uploadKept() async throws -> String {
        guard !kept.isEmpty else { return "" }
        do {
            let text = try await upload(PCM.wav(pcm: kept, sampleRate: sampleRate))
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch DashboardError.transcriptionUnavailable(let message) {
            throw DictationError.transcriptionUnavailable(message)
        } catch let error as DictationError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DictationError.failed(error.localizedDescription)
        }
    }

    private static func read(
        _ socket: any VoiceSocket,
        partials: AsyncStream<String>.Continuation,
        outcomes: AsyncStream<ServerUtteranceOutcome>.Continuation,
        onUnusable: @Sendable () -> Void
    ) async {
        while !Task.isCancelled {
            let message: VoiceSocketMessage
            do {
                message = try await socket.receive()
            } catch {
                let refused = error as? VoiceSocketError == .refused
                if refused { onUnusable() }
                outcomes.yield(.failed(socketUnusable: refused))
                return
            }
            guard case .text(let text) = message, let frame = VoiceFrame(text) else { continue }
            switch frame.type {
            case "partial":
                if let partial = frame.text { partials.yield(partial) }
            case "final":
                outcomes.yield(.final(frame.transcript ?? ""))
                return
            case "error":
                let noLive = frame.message?.contains("no live STT") == true
                if noLive { onUnusable() }
                outcomes.yield(.failed(socketUnusable: noLive))
                return
            default:
                continue
            }
        }
    }
}

// MARK: - Fallback recognizer

/// Uses `primary`; when it can't recognise on this device or server (`transcriptionUnavailable`) the `fallback` takes over
/// for the rest of the conversation, re-fed with the audio of the utterance in flight.
public final class FallbackRecognizer: VoiceRecognizing {
    private let primary: any VoiceRecognizing
    private let fallback: any VoiceRecognizing
    private let onFallback: @Sendable () -> Void
    private let switched = Atomic<Bool>(false)
    private let tuning: VoiceTuning

    public init(
        primary: any VoiceRecognizing,
        fallback: any VoiceRecognizing,
        onFallback: @escaping @Sendable () -> Void = {},
        tuning: VoiceTuning = .standard
    ) {
        self.primary = primary
        self.fallback = fallback
        self.onFallback = onFallback
        self.tuning = tuning
    }

    public func prepare() async {
        await primary.prepare()
        await fallback.prepare()
    }

    public func begin(sampleRate: Int) async throws -> any VoiceUtterance {
        if !switched.load(ordering: .relaxed) {
            do {
                let utterance = try await primary.begin(sampleRate: sampleRate)
                return FallbackUtterance(primary: utterance, sampleRate: sampleRate, owner: self, tuning: tuning)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                markSwitched()
            }
        }
        return try await fallback.begin(sampleRate: sampleRate)
    }

    fileprivate func markSwitched() {
        if !switched.exchange(true, ordering: .relaxed) { onFallback() }
    }

    fileprivate func beginFallback(sampleRate: Int) async throws -> any VoiceUtterance {
        try await fallback.begin(sampleRate: sampleRate)
    }
}

private actor FallbackUtterance: VoiceUtterance {
    private var current: any VoiceUtterance
    private let sampleRate: Int
    private let owner: FallbackRecognizer
    private var kept = Data()
    private var forwarder: Task<Void, Never>?
    nonisolated private let stream: AsyncStream<String>
    nonisolated private let sink: AsyncStream<String>.Continuation

    private let tuning: VoiceTuning

    init(primary: any VoiceUtterance, sampleRate: Int, owner: FallbackRecognizer, tuning: VoiceTuning) {
        current = primary
        self.sampleRate = sampleRate
        self.owner = owner
        self.tuning = tuning
        let channel = AsyncStream<String>.makeStream()
        stream = channel.stream
        sink = channel.continuation
    }

    nonisolated func partials() -> AsyncStream<String> { stream }

    func append(_ pcm: Data) async {
        if forwarder == nil { forward(current) }
        kept.append(pcm)
        let limit = sampleRate * 2 * Int(tuning.keptAudio.components.seconds)
        if kept.count > limit { kept.removeFirst(kept.count - limit) }
        await current.append(pcm)
    }

    func finish() async throws -> String {
        if forwarder == nil { forward(current) }
        do {
            let text = try await current.finish()
            sink.finish()
            return text
        } catch DictationError.transcriptionUnavailable {
            owner.markSwitched()
            let next = try await owner.beginFallback(sampleRate: sampleRate)
            current = next
            forwarder?.cancel()
            forward(next)
            await next.append(kept)
            defer { sink.finish() }
            return try await next.finish()
        } catch {
            sink.finish()
            throw error
        }
    }

    func cancel() async {
        forwarder?.cancel()
        sink.finish()
        await current.cancel()
    }

    private func forward(_ utterance: any VoiceUtterance) {
        let source = utterance.partials()
        let sink = sink
        forwarder = Task {
            for await partial in source { sink.yield(partial) }
        }
    }
}
