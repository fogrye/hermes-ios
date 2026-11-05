import Foundation
import HermesCore
import Network
import Security
import Synchronization
import Testing

@testable import HermesNetworking

@Suite("LoopbackRedirectListener")
struct LoopbackRedirectListenerTests {
    private func get(_ url: URL) async throws -> (String, HTTPURLResponse) {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        let text = try #require(String(bytes: data, encoding: .utf8))
        return (text, try #require(response as? HTTPURLResponse))
    }

    @Test func roundTripDeliversCodeAndStateAndRepliesWithHTML() async throws {
        let listener = LoopbackRedirectListener()
        let redirect = try await listener.start()
        defer { listener.stop() }

        #expect(redirect.scheme == "http")
        #expect(redirect.host == "127.0.0.1")
        #expect(redirect.path == "/callback")
        #expect((redirect.port ?? 0) > 0)

        var components = try #require(URLComponents(url: redirect, resolvingAgainstBaseURL: false))
        components.queryItems = [URLQueryItem(name: "code", value: "abc 123"), URLQueryItem(name: "state", value: "st&te")]
        let callbackURL = try #require(components.url)

        async let reply = get(callbackURL)
        let received = try await listener.waitForCallback()
        let (body, response) = try await reply

        #expect(response.statusCode == 200)
        #expect(response.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/html") == true)
        #expect(body.contains("Signed in — return to Hermes"))
        let items = URLComponents(url: received, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first { $0.name == "code" }?.value == "abc 123")
        #expect(items?.first { $0.name == "state" }?.value == "st&te")
        #expect(received.path == "/callback")
        #expect(received.port == redirect.port)
    }

    @Test func callbackArrivingBeforeWaitingIsNotLost() async throws {
        let listener = LoopbackRedirectListener()
        let redirect = try await listener.start()
        defer { listener.stop() }
        let url = try #require(URL(string: "\(redirect.absoluteString)?code=early&state=s"))
        _ = try await get(url)
        let received = try await listener.waitForCallback()
        #expect(received.query == "code=early&state=s")
    }

    @Test func otherPathsGet404AndDoNotCompleteTheWait() async throws {
        let listener = LoopbackRedirectListener()
        let redirect = try await listener.start()
        defer { listener.stop() }
        let port = try #require(redirect.port)
        let stray = try #require(URL(string: "http://127.0.0.1:\(port)/favicon.ico"))
        let (_, strayResponse) = try await get(stray)
        #expect(strayResponse.statusCode == 404)

        let real = try #require(URL(string: "\(redirect.absoluteString)?code=c&state=s"))
        _ = try await get(real)
        #expect(try await listener.waitForCallback().query == "code=c&state=s")
    }

    @Test func stopEndsAPendingWait() async throws {
        let listener = LoopbackRedirectListener()
        _ = try await listener.start()
        let waiting = Task { try await listener.waitForCallback() }
        listener.stop()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    @Test func cancellingTheWaitingTaskEndsTheWait() async throws {
        let listener = LoopbackRedirectListener()
        _ = try await listener.start()
        defer { listener.stop() }
        let waiting = Task { try await listener.waitForCallback() }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    @Test func firstCallbackWinsAndLaterRequestsAreRefused() async throws {
        let listener = LoopbackRedirectListener()
        let redirect = try await listener.start()
        defer { listener.stop() }
        let first = try #require(URL(string: "\(redirect.absoluteString)?code=first&state=s"))
        let forged = try #require(URL(string: "\(redirect.absoluteString)?code=forged&state=s"))

        let (_, firstResponse) = try await get(first)
        #expect(firstResponse.statusCode == 200)
        // The listener is closed after the first callback: the connection is refused or answered with a non-success.
        do {
            let (body, response) = try await get(forged)
            #expect(response.statusCode != 200)
            #expect(!body.contains("Signed in"))
        } catch {
            #expect(error is URLError)
        }
        #expect(try await listener.waitForCallback().query == "code=first&state=s")
    }

    @Test func providerErrorGetsAnErrorPageButStillCompletesTheWait() async throws {
        let listener = LoopbackRedirectListener()
        let redirect = try await listener.start()
        defer { listener.stop() }
        let url = try #require(URL(string: "\(redirect.absoluteString)?error=access_denied&state=s"))
        let (body, response) = try await get(url)
        #expect(response.statusCode == 400)
        #expect(!body.contains("Signed in"))
        #expect(body.contains("did not complete"))
        #expect(try await listener.waitForCallback().query == "error=access_denied&state=s")
    }

    /// An idle client connection: connected, never sends a byte. Resolves when the server side closes it.
    private func closedByServer(after action: () -> Void, port: UInt16) async throws {
        let connection = NWConnection(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp)
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = Mutex<CheckedContinuation<Void, any Error>?>(ready)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.withLock { $0.take() }?.resume()
                case let .failed(error): once.withLock { $0.take() }?.resume(throwing: error)
                default: break
                }
            }
            connection.start(queue: .global())
        }
        defer { connection.cancel() }
        await withCheckedContinuation { (closed: CheckedContinuation<Void, Never>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in closed.resume() }
            action()
        }
    }

    @Test func stopClosesAnIdleConnection() async throws {
        let listener = LoopbackRedirectListener()
        let redirect = try await listener.start()
        let port = try #require(redirect.port)
        // Returns only once the server side drops the silent client; hangs (test timeout) if stop() leaves it open.
        try await closedByServer(after: { listener.stop() }, port: UInt16(port))
    }

    @Test func idleConnectionsAreDroppedAfterTheTimeout() async throws {
        let listener = LoopbackRedirectListener(connectionTimeout: 0.2)
        let redirect = try await listener.start()
        defer { listener.stop() }
        let port = try #require(redirect.port)
        try await closedByServer(after: {}, port: UInt16(port))
    }

    @Test func eachListenerGetsItsOwnPort() async throws {
        let first = LoopbackRedirectListener()
        let second = LoopbackRedirectListener()
        let a = try await first.start()
        let b = try await second.start()
        defer { first.stop(); second.stop() }
        #expect(a.port != b.port)
    }

    @Test func requestLineParsing() {
        let complete = Data("GET /callback?code=1 HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
        #expect(LoopbackRedirectListener.requestTarget(in: complete) == "/callback?code=1")
        #expect(LoopbackRedirectListener.requestTarget(in: Data("GET /callback?cod".utf8)) == nil)  // line not complete yet
        #expect(LoopbackRedirectListener.requestTarget(in: Data("POST /callback HTTP/1.1\r\n".utf8))?.isEmpty == true)
    }
}

/// Serves a 302 from `/start` so the transport's redirect policy can be observed without a network.
private final class RedirectStub: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "redirect.test" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        if url.path == "/start" {
            let headers = ["Location": "/final", "Set-Cookie": "pkce=1; Path=/"]
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: headers)!
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "http://redirect.test/final")!), redirectResponse: redirect)
            // Like a real server, also deliver the 3xx itself: this is what the caller sees when it does not follow.
            client.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
        } else {
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data("final".utf8))
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@Suite("URLSessionHTTPTransport")
struct URLSessionHTTPTransportTests {
    private func transport() -> URLSessionHTTPTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectStub.self]
        return URLSessionHTTPTransport(configuration: configuration)
    }

    @Test func redirectsCanBeLeftUnfollowed() async throws {
        let (_, response) = try await transport().send(URLRequest(url: URL(string: "http://redirect.test/start")!), followRedirects: false)
        #expect(response.statusCode == 302)
        #expect(response.value(forHTTPHeaderField: "Location") == "/final")
        #expect(response.value(forHTTPHeaderField: "Set-Cookie") == "pkce=1; Path=/")
    }

    @Test func redirectsAreFollowedWhenRequested() async throws {
        let (data, response) = try await transport().send(URLRequest(url: URL(string: "http://redirect.test/start")!), followRedirects: true)
        #expect(response.statusCode == 200)
        #expect(String(bytes: data, encoding: .utf8) == "final")
    }

    @Test func realServerRoundTripWithoutAmbientCookies() async throws {
        let listener = LoopbackRedirectListener()
        let redirect = try await listener.start()
        defer { listener.stop() }
        let url = try #require(URL(string: "\(redirect.absoluteString)?code=1&state=2"))
        async let received = listener.waitForCallback()
        let (data, response) = try await URLSessionHTTPTransport().send(URLRequest(url: url), followRedirects: false)
        #expect(response.statusCode == 200)
        #expect(String(bytes: data, encoding: .utf8)?.contains("return to Hermes") == true)
        #expect(try await received.query == "code=1&state=2")
    }
}

@Suite("Account stores")
struct AccountStoreTests {
    private let account = Account(
        server: ServerAddress(baseURL: URL(string: "https://hermes.example.com")!),
        credential: .bearer(TokenSet(
            accessToken: "a",
            refreshToken: "r",
            expiresAt: Date(timeIntervalSince1970: 1_800_000_000),
            provider: "basic",
            userID: "u"
        )),
        displayName: "Tester"
    )

    @Test func inMemoryStoreSavesLoadsAndClears() throws {
        let store = InMemoryAccountStore()
        #expect(try store.load() == nil)
        try store.save(account)
        #expect(try store.load() == account)
        var rotated = account
        rotated.credential = .sessionToken("t")
        try store.save(rotated)  // overwrite
        #expect(try store.load() == rotated)
        try store.clear()
        #expect(try store.load() == nil)
        try store.clear()  // clearing twice is fine
    }

    @Test func inMemoryStoreIsSafeUnderConcurrency() async throws {
        let store = InMemoryAccountStore()
        let account = account
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    var copy = account
                    copy.displayName = "n\(index)"
                    try? store.save(copy)
                    _ = try? store.load()
                }
            }
        }
        #expect(try store.load()?.server == account.server)
    }

    @Test func inMemoryStoreCanBeSeeded() throws {
        #expect(try InMemoryAccountStore(account: account).load() == account)
    }

    /// The Keychain round trip needs a keychain the process may write to. Unit tests run on the Mac via `swift test`,
    /// where an unsigned test runner usually can't (errSecMissingEntitlement / user interaction); that case is
    /// reported and skipped. On iOS (simulator) the app's data-protection keychain is always available.
    @Test func keychainStoreRoundTrip() throws {
        let store = KeychainAccountStore(service: "xyz.kuvshynov.hermes.tests.\(UUID().uuidString)")
        do {
            try store.save(account)
        } catch let error as KeychainError {
            #if os(iOS)
            throw error
            #else
            Issue.record("Keychain unavailable in this macOS test process (\(error)); skipping round trip.", severity: .warning)
            return
            #endif
        }
        defer { try? store.clear() }
        #expect(try store.load() == account)

        var rotated = account
        rotated.displayName = "Renamed"
        try store.save(rotated)  // update path, not add
        #expect(try store.load()?.displayName == "Renamed")

        try store.clear()
        #expect(try store.load() == nil)
        try store.clear()
    }

    @Test func keychainStoreReportsMissingItemAsNil() throws {
        let store = KeychainAccountStore(service: "xyz.kuvshynov.hermes.tests.\(UUID().uuidString)")
        do {
            #expect(try store.load() == nil)
        } catch is KeychainError {
            #if os(iOS)
            throw KeychainError(status: errSecInteractionNotAllowed)
            #endif
        }
    }
}
