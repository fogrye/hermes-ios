import Foundation
import Synchronization

public enum VoiceSocketMessage: Sendable, Hashable {
    case text(String)
    case data(Data)
}

public enum VoiceSocketError: Error, Sendable, Hashable {
    /// The server refused the credential (close/HTTP 4401, 401) or the host/origin (4403, 403).
    case refused
    case closed
    /// The server closed the socket with a stated reason (vendor sockets explain quota and key refusals this way).
    case closedByServer(code: Int, reason: String)
    /// The keepalive found the peer unresponsive.
    case timedOut
}

public protocol VoiceSocket: Sendable {
    func send(text: String) async throws
    func send(data: Data) async throws
    func receive() async throws -> VoiceSocketMessage
    func close()
}

public protocol VoiceSocketConnecting: Sendable {
    func connect(_ request: URLRequest) -> any VoiceSocket
}

// MARK: - Keepalive

/// Pings an idle socket and reports it dead when pings stay unanswered. Any received frame or pong counts as activity.
final class VoiceKeepalive: Sendable {
    private struct State {
        var activity = false
        var outstanding = 0
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())
    private let interval: Duration
    private let limit: Int
    private let sleep: VoiceSleep
    private let ping: @Sendable (_ pong: @escaping @Sendable () -> Void) -> Void
    private let onDead: @Sendable () -> Void

    init(
        tuning: VoiceTuning,
        sleep: @escaping VoiceSleep,
        ping: @escaping @Sendable (_ pong: @escaping @Sendable () -> Void) -> Void,
        onDead: @escaping @Sendable () -> Void
    ) {
        interval = tuning.keepaliveInterval
        limit = tuning.keepaliveMissedPings
        self.sleep = sleep
        self.ping = ping
        self.onDead = onDead
    }

    func start() {
        let task = Task { [self] in await run() }
        state.withLock { $0.task = task }
    }

    func stop() {
        let task = state.withLock { state -> Task<Void, Never>? in
            defer { state.task = nil }
            return state.task
        }
        task?.cancel()
    }

    func noteActivity() {
        state.withLock {
            $0.activity = true
            $0.outstanding = 0
        }
    }

    private enum Tick { case quiet, sendPing, dead }

    private func tick() -> Tick {
        state.withLock { state in
            if state.activity {
                state.activity = false
                return .quiet
            }
            if state.outstanding >= limit { return .dead }
            state.outstanding += 1
            return .sendPing
        }
    }

    private func run() async {
        while !Task.isCancelled {
            do { try await sleep(interval) } catch { return }
            switch tick() {
            case .quiet:
                continue
            case .sendPing:
                ping { [weak self] in self?.noteActivity() }
            case .dead:
                onDead()
                return
            }
        }
    }
}

// MARK: - URLSession transport

/// `URLSessionWebSocketTask` transport for the audio sockets.
public struct URLSessionVoiceSockets: VoiceSocketConnecting {
    private let tuning: VoiceTuning
    private let sleep: VoiceSleep
    private let session: URLSession

    public init(tuning: VoiceTuning = .standard, sleep: @escaping VoiceSleep = ContinuousClock.voiceSleep) {
        self.tuning = tuning
        self.sleep = sleep
        session = URLSession(configuration: .default)
    }

    public func connect(_ request: URLRequest) -> any VoiceSocket {
        var request = request
        request.networkServiceType = .avStreaming
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = tuning.socketMaxMessageBytes
        let socket = URLSessionVoiceSocket(task: task, tuning: tuning, sleep: sleep)
        socket.open()
        return socket
    }
}

final class URLSessionVoiceSocket: VoiceSocket {
    private let task: URLSessionWebSocketTask
    private let keepalive = Mutex<VoiceKeepalive?>(nil)
    private let timedOut = Atomic<Bool>(false)
    private let tuning: VoiceTuning
    private let sleep: VoiceSleep

    init(task: URLSessionWebSocketTask, tuning: VoiceTuning, sleep: @escaping VoiceSleep) {
        self.task = task
        self.tuning = tuning
        self.sleep = sleep
    }

    func open() {
        let task = task
        let keepalive = VoiceKeepalive(
            tuning: tuning,
            sleep: sleep,
            ping: { pong in task.sendPing { error in if error == nil { pong() } } },
            onDead: { [weak self] in
                self?.timedOut.store(true, ordering: .relaxed)
                task.cancel(with: .abnormalClosure, reason: nil)
            }
        )
        self.keepalive.withLock { $0 = keepalive }
        task.resume()
        keepalive.start()
    }

    func send(text: String) async throws {
        try await perform { try await task.send(.string(text)) }
    }

    func send(data: Data) async throws {
        try await perform { try await task.send(.data(data)) }
    }

    func receive() async throws -> VoiceSocketMessage {
        let message = try await perform { try await task.receive() }
        keepalive.withLock { $0 }?.noteActivity()
        switch message {
        case .string(let text): return .text(text)
        case .data(let data): return .data(data)
        @unknown default: return .data(Data())
        }
    }

    func close() {
        keepalive.withLock { $0 }?.stop()
        task.cancel(with: .goingAway, reason: nil)
    }

    private func perform<Value>(_ body: () async throws -> Value) async throws -> Value {
        do {
            return try await body()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw mapped(error)
        }
    }

    private func mapped(_ error: any Error) -> VoiceSocketError {
        if timedOut.load(ordering: .relaxed) { return .timedOut }
        if [4401, 4403].contains(task.closeCode.rawValue) { return .refused }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, [401, 403].contains(status) { return .refused }
        if task.closeCode != .invalid, let data = task.closeReason,
           let reason = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return .closedByServer(code: task.closeCode.rawValue, reason: reason)
        }
        return .closed
    }
}
