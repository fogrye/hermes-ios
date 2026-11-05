import Foundation
import HermesCore
import Network
import Synchronization
import Testing

@testable import HermesNetworking

/// One-shot loopback HTTP server: answers every connection with `response(head)` and records the request heads.
private final class LoopbackServer: Sendable {
    private let listener: NWListener
    private let heads = Mutex<[String]>([])
    private let respond: @Sendable (String) -> String

    init(respond: @escaping @Sendable (String) -> String) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.respond = respond
    }

    var requestHeads: [String] { heads.withLock { $0 } }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let head = data.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                self.heads.withLock { $0.append(head) }
                connection.send(content: Data(self.respond(head).utf8), completion: .contentProcessed { _ in connection.cancel() })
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

    func stop() { listener.cancel() }
}

private func okJSON(_ body: String) -> String {
    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
}

@Suite("URLSessionHTTPTransport on the wire", .serialized, .timeLimit(.minutes(1)))
struct LoopbackTransportTests {
    @Test("an explicit Cookie header is sent as given; the transport adds no cookies of its own")
    func cookieHeaderIsSentVerbatim() async throws {
        let server = try LoopbackServer { _ in okJSON("{}") }
        let port = try await server.start()
        defer { server.stop() }

        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/api/status")))
        request.setValue("authelia_session=SESSION", forHTTPHeaderField: "Cookie")
        let (_, response) = try await URLSessionHTTPTransport().send(request, followRedirects: false)

        #expect(response.statusCode == 200)
        let lines = try #require(server.requestHeads.first).components(separatedBy: "\r\n")
        #expect(lines.filter { $0.lowercased().hasPrefix("cookie:") } == ["Cookie: authelia_session=SESSION"])
    }

    @Test("Set-Cookie from a response is not kept: the next request carries nothing")
    func transportKeepsNoCookies() async throws {
        let server = try LoopbackServer { _ in
            let body = "{}"
            return "HTTP/1.1 200 OK\r\nSet-Cookie: authelia_session=ANON; Path=/\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        }
        let port = try await server.start()
        defer { server.stop() }

        let transport = URLSessionHTTPTransport()
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/api/status"))
        _ = try await transport.send(URLRequest(url: url), followRedirects: false)
        _ = try await transport.send(URLRequest(url: url), followRedirects: false)

        #expect(server.requestHeads.count == 2)
        #expect(server.requestHeads.allSatisfy { !$0.lowercased().contains("\r\ncookie:") })
    }

    @Test("a followed redirect to another origin never carries Cookie or Authorization along")
    func crossOriginRedirectStripsCredentials() async throws {
        let target = try LoopbackServer { _ in okJSON("{}") }
        let targetPort = try await target.start()
        defer { target.stop() }
        let origin = try LoopbackServer { _ in
            "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(targetPort)/login\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        let originPort = try await origin.start()
        defer { origin.stop() }

        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(originPort)/")))
        request.setValue("authelia_session=SESSION", forHTTPHeaderField: "Cookie")
        request.setValue("Bearer SECRET", forHTTPHeaderField: "Authorization")
        request.setValue("TOKEN", forHTTPHeaderField: "X-Hermes-Session-Token")
        let (_, response) = try await URLSessionHTTPTransport().send(request, followRedirects: true)

        #expect(response.statusCode == 200)
        #expect(origin.requestHeads.count == 1)
        let first = try #require(origin.requestHeads.first).lowercased()
        #expect(first.contains("cookie: authelia_session=session"), "the original origin still gets its credentials")
        let followed = try #require(target.requestHeads.first).lowercased()
        #expect(!followed.contains("cookie:"))
        #expect(!followed.contains("authorization:"))
        #expect(!followed.contains("x-hermes-session-token:"))
    }

    @Test("a redirect within the same origin keeps the credentials")
    func sameOriginRedirectKeepsCredentials() async throws {
        let server = try LoopbackServer { head in
            guard head.hasPrefix("GET /start") else { return okJSON("{}") }
            return "HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        let port = try await server.start()
        defer { server.stop() }

        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/start")))
        request.setValue("authelia_session=SESSION", forHTTPHeaderField: "Cookie")
        _ = try await URLSessionHTTPTransport().send(request, followRedirects: true)

        let heads = server.requestHeads.map { $0.lowercased() }
        #expect(heads.count == 2)
        #expect(heads.allSatisfy { $0.contains("cookie: authelia_session=session") })
    }
}
