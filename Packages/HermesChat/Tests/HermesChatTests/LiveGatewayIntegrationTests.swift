import CryptoKit
import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

/// Runs against a real Hermes dashboard. Skipped unless `HERMES_LIVE_URL` (e.g. `http://127.0.0.1:9119`) and
/// `HERMES_LIVE_PASSWORD` are set; `HERMES_LIVE_USERNAME` defaults to `tester`. Performs ONE password sign-in
/// (the endpoint is rate limited) and one tiny model turn.
@Suite("Live gateway integration", .serialized, .timeLimit(.minutes(3)))
struct LiveGatewayIntegrationTests {
    private static let env = ProcessInfo.processInfo.environment
    private static let live = env["HERMES_LIVE_URL"] != nil && env["HERMES_LIVE_PASSWORD"] != nil

    @Test("sign in, connect, list bots, create a hidden session, stream a turn into the reducer", .enabled(if: Self.live))
    func liveTurn() async throws {
        let base = try #require(URL(string: Self.env["HERMES_LIVE_URL"] ?? ""))
        let broker = PasswordBroker(base: base)
        let token = try await broker.signIn(
            username: Self.env["HERMES_LIVE_USERNAME"] ?? "tester",
            password: try #require(Self.env["HERMES_LIVE_PASSWORD"])
        )

        let client = GatewayClient(connectionURL: { try await broker.webSocketURL(token: token) })
        let events = client.events()
        await client.start()
        defer { Task { await client.stop() } }

        var states = client.connectionStates().makeAsyncIterator()
        while let state = await states.next() {
            if state == .connected { break }
            if case .reconnecting = state { Issue.record("gateway failed to connect"); return }
        }

        let bots = try await client.listBots()
        #expect(!bots.isEmpty)
        let bot = bots.first { $0.isDefault } ?? bots[0]

        let session = try await client.createSession(profile: bot.name, title: "ios-integration-test", hidden: true)
        #expect(!session.runtimeID.isEmpty)
        #expect(!session.storedID.isEmpty)

        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "Reply with exactly: pong", attachments: [], at: Date())
        let receipt = try await client.submit(runtimeID: session.runtimeID, text: "Reply with exactly: pong")
        transcript.updateDelivery(of: "local-1", to: .sent)
        transcript.setRunning(true, at: Date())
        #expect([.streaming, .queued, .steered, .redirected].contains(receipt.status))

        let seed = transcript
        let final = try await withThrowingTaskGroup(of: ChatTranscript?.self) { group in
            group.addTask {
                var local = seed
                for await event in events where event.sessionID == session.runtimeID {
                    local.apply(event, at: Date())
                    if case .messageComplete = event.kind { return local }
                    if case .error = event.kind { return local }
                }
                return local
            }
            group.addTask {
                try await Task.sleep(for: .seconds(120))
                throw GatewayError.timeout(method: "live turn")
            }
            let first = try await group.next()
            group.cancelAll()
            return first.flatMap { $0 }
        }
        transcript = try #require(final)

        #expect(!transcript.isRunning)
        let assistantTexts = transcript.items.compactMap { item -> String? in
            if case let .assistant(message) = item { return message.text }
            return nil
        }
        let last = try #require(assistantTexts.last)
        #expect(last.lowercased().contains("pong"), "assistant said: \(last)")
        #expect(transcript.items.allSatisfy { item in
            if case let .assistant(message) = item { return !message.isStreaming }
            return true
        })
    }
}

/// The native broker flow from the backend contract §2 (password login → bearer token → WS ticket), done inline.
private final class PasswordBroker: NSObject, URLSessionTaskDelegate, Sendable {
    let base: URL
    private let session: URLSession

    init(base: URL) {
        self.base = base
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        let delegate = NoRedirect()
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        super.init()
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    private func b64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func signIn(username: String, password: String) async throws -> String {
        let verifier = b64url(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        let challenge = b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = b64url(Data((0..<16).map { _ in UInt8.random(in: 0...255) }))
        let redirect = "http://127.0.0.1:53111/callback"

        var components = URLComponents(url: base.appendingPathComponent("auth/native/authorize"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            .init(name: "provider", value: "basic"), .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "redirect_uri", value: redirect),
            .init(name: "state", value: state),
        ]
        let (_, authorize) = try await session.data(from: components.url!)
        let http = try #require(authorize as? HTTPURLResponse)
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
        }
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: headers, for: components.url!)
            .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        try #require(!cookie.isEmpty, "authorize returned no cookie (status \(http.statusCode))")

        var login = URLRequest(url: base.appendingPathComponent("auth/password-login"))
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.setValue(cookie, forHTTPHeaderField: "Cookie")
        login.httpBody = try JSONSerialization.data(withJSONObject: [
            "provider": "basic", "username": username, "password": password, "next": "",
        ])
        let (loginData, loginResponse) = try await session.data(for: login)
        let loginBody = String(data: loginData, encoding: .utf8) ?? "<non-UTF-8 body>"
        try #require((loginResponse as? HTTPURLResponse)?.statusCode == 200, "login failed: \(loginBody)")
        let next = try #require((try JSONSerialization.jsonObject(with: loginData) as? [String: Any])?["next"] as? String)
        let callback = try #require(URLComponents(string: next))
        let code = try #require(callback.queryItems?.first { $0.name == "code" }?.value)
        #expect(callback.queryItems?.first { $0.name == "state" }?.value == state)

        var tokenRequest = URLRequest(url: base.appendingPathComponent("auth/native/token"))
        tokenRequest.httpMethod = "POST"
        tokenRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        tokenRequest.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": verifier])
        let (tokenData, tokenResponse) = try await session.data(for: tokenRequest)
        try #require((tokenResponse as? HTTPURLResponse)?.statusCode == 200)
        return try #require((try JSONSerialization.jsonObject(with: tokenData) as? [String: Any])?["access_token"] as? String)
    }

    /// Mints a fresh single-use ticket and returns the `ws(s)` URL.
    func webSocketURL(token: String) async throws -> URL {
        var request = URLRequest(url: base.appendingPathComponent("api/auth/ws-ticket"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let ticket = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["ticket"] as? String else {
            throw GatewayError.rpc(code: 401, message: "ticket request failed")
        }
        var components = URLComponents(url: base.appendingPathComponent("api/ws"), resolvingAgainstBaseURL: false)!
        components.scheme = base.scheme == "https" ? "wss" : "ws"
        components.queryItems = [URLQueryItem(name: "ticket", value: ticket)]
        return components.url!
    }
}
