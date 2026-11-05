import Foundation
import Network
import Synchronization
import Testing
@testable import HermesGateway

/// The real `URLSessionWebSocketTransport` against a raw loopback listener: what actually goes out with the HTTP upgrade.
@Suite("URLSessionWebSocketTransport upgrade request", .serialized, .timeLimit(.minutes(1)))
struct WebSocketUpgradeHeaderTests {
    /// Accepts one connection, captures the request head and drops the connection.
    private final class HeadCatcher: Sendable {
        private let listener: NWListener
        private let head = Mutex<String?>(nil)
        private let waiter = Mutex<CheckedContinuation<String, Never>?>(nil)

        init() throws {
            listener = try NWListener(using: .tcp, on: .any)
        }

        func start() async throws -> UInt16 {
            listener.newConnectionHandler = { [self] connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    let text = data.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                    self.deliver(text)
                    connection.cancel()
                }
            }
            return try await withCheckedThrowingContinuation { continuation in
                let resumed = Mutex(false)
                listener.stateUpdateHandler = { [listener] state in
                    switch state {
                    case .ready:
                        if resumed.withLock({ let was = $0; $0 = true; return !was }), let port = listener.port?.rawValue {
                            continuation.resume(returning: port)
                        }
                    case let .failed(error):
                        if resumed.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume(throwing: error) }
                    default: break
                    }
                }
                listener.start(queue: .global())
            }
        }

        private func deliver(_ text: String) {
            let continuation = waiter.withLock { state -> CheckedContinuation<String, Never>? in
                defer { state = nil }
                return state
            }
            if let continuation { continuation.resume(returning: text) } else { head.withLock { $0 = text } }
        }

        func requestHead() async -> String {
            await withCheckedContinuation { continuation in
                if let ready = head.withLock({ $0 }) {
                    continuation.resume(returning: ready)
                } else {
                    waiter.withLock { $0 = continuation }
                }
            }
        }

        func stop() { listener.cancel() }
    }

    @Test("a Cookie header on the request goes out with the upgrade, exactly as given")
    func cookieHeaderReachesTheServer() async throws {
        let server = try HeadCatcher()
        let port = try await server.start()
        defer { server.stop() }

        var request = URLRequest(url: try #require(URL(string: "ws://127.0.0.1:\(port)/api/ws?ticket=T")))
        request.setValue("authelia_session=SESSION; own=OWN", forHTTPHeaderField: "Cookie")
        let transport = URLSessionWebSocketTransport(request: request)
        defer { transport.close() }

        let head = await server.requestHead()
        let lines = head.components(separatedBy: "\r\n")
        #expect(lines.first == "GET /api/ws?ticket=T HTTP/1.1")
        #expect(lines.contains("Cookie: authelia_session=SESSION; own=OWN"))
        #expect(lines.contains { $0.lowercased().hasPrefix("upgrade: websocket") })
    }

    @Test("without a Cookie header none is invented (no ambient cookie jar)")
    func noAmbientCookies() async throws {
        let server = try HeadCatcher()
        let port = try await server.start()
        defer { server.stop() }

        let transport = URLSessionWebSocketTransport(url: try #require(URL(string: "ws://127.0.0.1:\(port)/api/ws")))
        defer { transport.close() }

        let head = await server.requestHead()
        #expect(!head.lowercased().contains("\r\ncookie:"))
    }
}
