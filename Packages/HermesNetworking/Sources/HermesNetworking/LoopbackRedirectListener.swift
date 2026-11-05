import Foundation
import Network
import Synchronization

/// A one-shot HTTP listener on `127.0.0.1` that receives the OAuth redirect (RFC 8252 §7.3).
///
/// `start()` returns the redirect URI to register. The first `GET /callback…` completes `waitForCallback()`, is
/// answered with a small page, and closes the listener: later requests are refused, so a second (forged) redirect can
/// never replace the first. `waitForCallback()` is meant to be awaited once.
public final class LoopbackRedirectListener: Sendable {
    private struct State {
        var listener: NWListener?
        var port: UInt16?
        var stopped = false
        var callbackAccepted = false
        var connections: [ObjectIdentifier: NWConnection] = [:]
    }

    private static let maxRequestBytes = 16 * 1024

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "xyz.kuvshynov.hermes.loopback-listener")
    private let connectionTimeout: TimeInterval
    private let callbacks: AsyncStream<URL>
    private let callbackSink: AsyncStream<URL>.Continuation

    /// - Parameter connectionTimeout: how long one connection may stay open before it is dropped (slow or idle clients).
    public init(connectionTimeout: TimeInterval = 10) {
        self.connectionTimeout = connectionTimeout
        (callbacks, callbackSink) = AsyncStream.makeStream(of: URL.self, bufferingPolicy: .bufferingOldest(1))
    }

    deinit {
        stop()
    }

    /// Binds a system-chosen port on 127.0.0.1 and returns `http://127.0.0.1:<port>/callback`.
    /// Fails when the listener cannot become ready (`.failed` or `.waiting`).
    public func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)

        let accepted = state.withLock { state -> Bool in
            guard !state.stopped, state.listener == nil else { return false }
            state.listener = listener
            return true
        }
        guard accepted else { throw LoopbackError.alreadyStarted }

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            self.accept(connection)
        }

        let port: NWEndpoint.Port
        do {
            port = try await withCheckedThrowingContinuation { continuation in
                let pending = Mutex<CheckedContinuation<NWEndpoint.Port, any Error>?>(continuation)
                listener.stateUpdateHandler = { [weak self] newState in
                    switch newState {
                    case .ready:
                        if let port = listener.port {
                            self?.state.withLock { $0.port = port.rawValue }
                            pending.withLock { $0.take() }?.resume(returning: port)
                        } else {
                            pending.withLock { $0.take() }?.resume(throwing: LoopbackError.noPort)
                        }
                    case let .failed(error), let .waiting(error):
                        // `.waiting` on a loopback listener means the port cannot be bound; there is nothing to wait for.
                        pending.withLock { $0.take() }?.resume(throwing: error)
                        listener.cancel()
                    case .cancelled:
                        pending.withLock { $0.take() }?.resume(throwing: CancellationError())
                        self?.callbackSink.finish()
                    default:
                        break
                    }
                }
                listener.start(queue: queue)
            }
        } catch {
            stop()
            throw error
        }
        return URL(string: "http://127.0.0.1:\(port.rawValue)/callback")!
    }

    /// The full callback URL (`code`, `state`, …). Ends with `CancellationError` when stopped or cancelled first.
    public func waitForCallback() async throws -> URL {
        for await url in callbacks { return url }
        throw CancellationError()
    }

    /// Closes the listener and every open connection, and ends a pending `waitForCallback()`.
    public func stop() {
        let (listener, connections) = state.withLock { state -> (NWListener?, [NWConnection]) in
            state.stopped = true
            defer {
                state.listener = nil
                state.connections = [:]
            }
            return (state.listener, Array(state.connections.values))
        }
        listener?.cancel()
        for connection in connections { connection.cancel() }
        callbackSink.finish()
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let admitted = state.withLock { state -> Bool in
            guard !state.stopped, !state.callbackAccepted else { return false }
            state.connections[id] = connection
            return true
        }
        guard admitted else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .cancelled, .failed:
                self?.state.withLock { _ = $0.connections.removeValue(forKey: id) }
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + connectionTimeout) { connection.cancel() }
        receive(on: connection, buffered: Data())
    }

    private func receive(on connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequestBytes) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffered
            if let data { buffer.append(data) }
            if let target = Self.requestTarget(in: buffer) {
                self.respond(to: target, on: connection)
            } else if error != nil || isComplete || buffer.count >= Self.maxRequestBytes {
                connection.cancel()
            } else {
                self.receive(on: connection, buffered: buffer)
            }
        }
    }

    /// The request-target of the first request line once it is complete, e.g. `/callback?code=…`.
    /// `""` for a complete request line that is not a `GET`; `nil` while the line is incomplete.
    static func requestTarget(in data: Data) -> String? {
        guard let end = data.firstRange(of: Data("\r\n".utf8)),
              let line = String(data: data[..<end.lowerBound], encoding: .utf8)
        else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return "" }
        return String(parts[1])
    }

    private func respond(to target: String, on connection: NWConnection) {
        let isCallbackPath = target == "/callback" || target.hasPrefix("/callback?")
        // First callback wins; the listener then closes so nothing can replace it.
        let callbackURL: URL? = isCallbackPath ? state.withLock { state in
            guard !state.callbackAccepted, !state.stopped, let port = state.port else { return nil }
            state.callbackAccepted = true
            return URL(string: "http://127.0.0.1:\(port)\(target)")
        } : nil

        let status: String
        let body: String
        if let callbackURL {
            callbackSink.yield(callbackURL)
            let queryItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems
            let failed = queryItems?.contains { $0.name == "error" } == true
            status = failed ? "400 Bad Request" : "200 OK"
            body = failed ? Self.failurePage : Self.successPage
            state.withLock { $0.listener }?.cancel()
        } else {
            status = "404 Not Found"
            body = "Not found"
        }

        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(
            content: Data((head + body).utf8),
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }

    private static func page(_ message: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">\
        <title>Hermes</title><style>body{font-family:-apple-system,sans-serif;display:flex;min-height:100vh;\
        align-items:center;justify-content:center;margin:0;text-align:center}</style></head>\
        <body><p><strong>\(message)</strong></p></body></html>
        """
    }

    private static let successPage = page("Signed in — return to Hermes")
    private static let failurePage = page("Sign-in did not complete — return to Hermes and try again")
}

public enum LoopbackError: Error, Equatable, Sendable {
    case alreadyStarted
    case noPort
}
