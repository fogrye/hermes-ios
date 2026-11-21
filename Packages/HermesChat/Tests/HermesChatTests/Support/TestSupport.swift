import Foundation
import HermesCore
import HermesGateway
import Synchronization

import Testing

/// Records a test failure and returns `Void` so it can be used as `guard … else { return fail("…") }`.
func fail(_ message: String) {
    Issue.record(Comment(rawValue: message))
}

// MARK: - Fixtures

enum Fixture {
    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") else {
            throw FixtureError.missing(name)
        }
        return try Data(contentsOf: url)
    }

    static func lines(_ name: String) throws -> [String] {
        guard let text = String(data: try data(name), encoding: .utf8) else { throw FixtureError.notUTF8(name) }
        return text.split(separator: "\n").map(String.init)
    }

    static func frames(_ name: String) throws -> [GatewayFrame] {
        try lines(name).map { try GatewayFrame.decode(line: $0) }
    }

    static func rawMessages(_ name: String = "session-messages.json") throws -> [RawMessage] {
        struct Envelope: Decodable { var messages: [RawMessage] }
        return try JSONDecoder().decode(Envelope.self, from: data(name)).messages
    }

    enum FixtureError: Error { case missing(String), notUTF8(String) }
}

// MARK: - Polling helper (no sleeps: yields until the condition holds)

struct EventuallyTimeout: Error, CustomStringConvertible {
    var description: String
}

func eventually(_ what: String = "condition", _ condition: @Sendable () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        if ContinuousClock.now > deadline { throw EventuallyTimeout(description: "timed out waiting for \(what)") }
        await Task.yield()
    }
}

// MARK: - Fake WebSocket

/// Scriptable socket: `push` delivers server → client text; `sent` records client → server text.
final class FakeWebSocket: WebSocketTransport, Sendable {
    private struct State {
        var queue: [String] = []
        var waiter: CheckedContinuation<String, any Error>?
        var sent: [String] = []
        var closed = false
        var closeCode = 1006
    }

    private let state = Mutex(State())
    let url: URL

    init(url: URL) { self.url = url }

    var sent: [String] { state.withLock { $0.sent } }
    var isClosed: Bool { state.withLock { $0.closed } }

    func send(_ text: String) async throws {
        try state.withLock { state in
            if state.closed { throw GatewayError.closed(code: 1006) }
            state.sent.append(text)
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            enum Action { case value(String), fail(Int), wait }
            let action = state.withLock { state -> Action in
                if !state.queue.isEmpty { return .value(state.queue.removeFirst()) }
                if state.closed { return .fail(state.closeCode) }
                state.waiter = continuation
                return .wait
            }
            switch action {
            case let .value(text): continuation.resume(returning: text)
            case let .fail(code): continuation.resume(throwing: GatewayError.closed(code: code))
            case .wait: break
            }
        }
    }

    /// Server → client message (one WebSocket text message; may contain several newline-separated objects).
    func push(_ text: String) {
        let waiter = state.withLock { state -> CheckedContinuation<String, any Error>? in
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter
            }
            state.queue.append(text)
            return nil
        }
        waiter?.resume(returning: text)
    }

    func pushReady() {
        push(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"heartbeat":true}}}"#)
    }

    /// Simulates the server dropping the connection (WebSocket close code 1006 unless given).
    func close() { drop(code: 1006) }

    func drop(code: Int) {
        let waiter = state.withLock { state -> CheckedContinuation<String, any Error>? in
            if !state.closed { state.closeCode = code }
            state.closed = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(throwing: GatewayError.closed(code: code))
    }

    /// Sent frames decoded as JSON objects.
    var sentObjects: [[String: JSONValue]] {
        sent.compactMap { JSONValue.parse($0)?.objectValue }
    }

    func sentFrame(method: String) -> [String: JSONValue]? {
        sentObjects.first { $0["method"]?.stringValue == method }
    }

    /// Every sent frame of this method, in order.
    func sentFrames(method: String) -> [[String: JSONValue]] {
        sentObjects.filter { $0["method"]?.stringValue == method }
    }
}

/// Hands out fake sockets and records the URLs the client asked for.
final class FakeSocketFactory: Sendable {
    private struct State {
        var sockets: [FakeWebSocket] = []
        var failuresRemaining = 0
        var autoReady = true
    }

    private let state = Mutex(State())

    var sockets: [FakeWebSocket] { state.withLock { $0.sockets } }

    func failNext(_ count: Int) { state.withLock { $0.failuresRemaining = count } }
    func setAutoReady(_ value: Bool) { state.withLock { $0.autoReady = value } }

    var factory: WebSocketTransportFactory {
        { [self] url in
            let outcome = state.withLock { state -> FakeWebSocket? in
                if state.failuresRemaining > 0 {
                    state.failuresRemaining -= 1
                    return nil
                }
                let socket = FakeWebSocket(url: url)
                state.sockets.append(socket)
                if state.autoReady { socket.pushReady() }
                return socket
            }
            guard let socket = outcome else { throw GatewayError.closed(code: nil) }
            return socket
        }
    }

    private let requestLog = Mutex<[URLRequest]>([])

    /// Upgrade requests in connection order, for the request-based factory.
    var requests: [URLRequest] { requestLog.withLock { $0 } }

    /// `factory` for clients built with `connectionRequest:`; also records the full upgrade request (headers included).
    var requestFactory: WebSocketRequestTransportFactory {
        { [self] request in
            requestLog.withLock { $0.append(request) }
            guard let url = request.url else { throw URLError(.badURL) }
            return try await factory(url)
        }
    }
}

// MARK: - Manual sleeper

/// Replaces `Task.sleep`: sleeps whose duration satisfies `autoRelease` return immediately; the others suspend until
/// `release(_:)` (or cancellation). `recorded` lists the durations of the auto-released sleeps (the backoff delays).
final class ManualSleeper: Sendable {
    private struct Waiter {
        var id: Int
        var duration: Duration
        var continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var waiters: [Waiter] = []
        var recorded: [Duration] = []
        var nextID = 0
        var autoRelease: @Sendable (Duration) -> Bool = { _ in false }
    }

    private let state = Mutex(State())

    func setAutoRelease(_ predicate: @escaping @Sendable (Duration) -> Bool) {
        state.withLock { $0.autoRelease = predicate }
    }

    var recorded: [Duration] { state.withLock { $0.recorded } }

    func waiting(_ duration: Duration) -> Bool {
        state.withLock { $0.waiters.contains { $0.duration == duration } }
    }

    func waitForSleeper(_ duration: Duration) async throws {
        try await eventually("sleeper \(duration)") { self.waiting(duration) }
    }

    /// Wakes the oldest sleeper of that duration.
    func release(_ duration: Duration) {
        let waiter = state.withLock { state -> Waiter? in
            guard let index = state.waiters.firstIndex(where: { $0.duration == duration }) else { return nil }
            return state.waiters.remove(at: index)
        }
        waiter?.continuation.resume()
    }

    func sleep(_ duration: Duration) async throws {
        let auto = state.withLock { state -> Bool in
            let auto = state.autoRelease(duration)
            if auto { state.recorded.append(duration) }
            return auto
        }
        if auto {
            try Task.checkCancellation()
            return
        }
        let id = state.withLock { state -> Int in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                state.withLock { $0.waiters.append(Waiter(id: id, duration: duration, continuation: continuation)) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> Waiter? in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: index)
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Clock

final class TestClock: Sendable {
    private let current = Mutex(Date(timeIntervalSince1970: 1_000_000))
    var now: Date { current.withLock { $0 } }
    func advance(by seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

// MARK: - Counter

final class Counter: Sendable {
    private let value = Mutex(0)
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
    var count: Int { value.withLock { $0 } }
}
