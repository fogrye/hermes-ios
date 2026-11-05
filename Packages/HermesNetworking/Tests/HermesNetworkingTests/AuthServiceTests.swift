import CryptoKit
import Foundation
import HermesCore
import Synchronization
import Testing

@testable import HermesNetworking

@Suite("AuthService")
struct AuthServiceTests {
    private let meJSON = #"{"user_id":"tester","email":null,"display_name":"Test User","provider":"basic"}"#
    private let tokenJSON =
        #"{"access_token":"AT","refresh_token":"RT","token_type":"Bearer","expires_at":1793877246,"#
        + #""provider":"basic","user_id":"tester"}"#

    // MARK: Discovery

    @Test func discoveryCombinesStatusAndProviders() async throws {
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/api/status":
                .json(
                    #"{"version":"0.22.7","auth_required":true,"auth_providers":["basic"],"#
                        + #""auth_flows":["cookie","native_pkce"]}"#
                )
            case "/api/auth/providers":
                .json(
                    #"{"providers":[{"name":"basic","display_name":"Username & Password","supports_password":true},"#
                        + #"{"name":"nous","display_name":"Nous","supports_password":false}]}"#
                )
            default: .empty(404)
            }
        }
        let discovery = try await AuthService(transport: transport).discover(testServer)
        #expect(discovery.status.version == "0.22.7")
        #expect(discovery.requiresSignIn)
        #expect(discovery.passwordProviders.map(\.name) == ["basic"])
        #expect(discovery.browserProviders.map(\.name) == ["nous"])
        #expect(transport.requests.allSatisfy { $0.method == "GET" })
    }

    @Test func discoveryToleratesUnavailableProviderRegistry() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/api/status" ? .json(#"{"auth_required":true}"#) : .json(503, #"{"detail":"down"}"#)
        }
        let discovery = try await AuthService(transport: transport).discover(testServer)
        #expect(discovery.providers.isEmpty)
        #expect(discovery.requiresSignIn)
    }

    /// Observed on a real gate-off dashboard: `/api/auth/providers` answers 401 without the SPA session token.
    @Test func gateOffDashboardIsDiscoveredWithoutAskingForProviders() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/api/status"
                ? .json(#"{"version":"0.22.7","auth_required":false}"#)
                : .json(401, #"{"detail":"Unauthorized"}"#)
        }
        let discovery = try await AuthService(transport: transport).discover(testServer)
        #expect(!discovery.requiresSignIn)
        #expect(discovery.providers.isEmpty)
        #expect(transport.requests.map(\.path) == ["/api/status"])
    }

    @Test func discoveryReportsStatusFailureAndUnreachableHost() async throws {
        let failing = FakeHTTPTransport { _ in .json(500, #"{"detail":"boom"}"#) }
        await #expect(throws: DashboardError.http(status: 500, detail: "boom")) {
            try await AuthService(transport: failing).discover(testServer)
        }
        let offline = FakeHTTPTransport { _ in throw URLError(.cannotConnectToHost) }
        await #expect {
            try await AuthService(transport: offline).discover(testServer)
        } throws: { error in
            if case .unreachable? = error as? DashboardError { return true }
            return false
        }
    }

    @Test func plainHTTPToPublicHostIsRefusedBeforeAnyRequest() async {
        let transport = FakeHTTPTransport { _ in .empty(500) }
        let insecure = ServerAddress(baseURL: URL(string: "http://example.com")!)
        let service = AuthService(transport: transport)
        await #expect(throws: AuthError.insecureServer) { try await service.discover(insecure) }
        await #expect(throws: AuthError.insecureServer) {
            try await service.signInWithPassword(server: insecure, provider: "basic", username: "u", password: "p")
        }
        await #expect(throws: AuthError.insecureServer) { try await service.signInWithSessionToken(server: insecure, token: "t") }
        await #expect(throws: AuthError.insecureServer) { try await service.connectWithoutSignIn(server: insecure) }
        #expect(transport.requests.isEmpty)
    }

    // MARK: Password flow

    /// Plays a healthy dashboard; `login` decides what `/auth/password-login` answers given the PKCE `state`.
    private func brokerTransport(
        login: @escaping @Sendable (_ state: String, _ request: FakeHTTPTransport.Recorded) -> FakeHTTPTransport.Reply
    ) -> FakeHTTPTransport {
        let state = Mutex<String>("")
        let me = meJSON
        let token = tokenJSON
        return FakeHTTPTransport { request in
            switch request.path {
            case "/auth/native/authorize":
                state.withLock { $0 = request.query["state"] ?? "" }
                let cookie = "hermes_session_pkce=pkce-cookie; HttpOnly; Max-Age=600; Path=/; SameSite=lax"
                return .empty(302, headers: ["Location": "/login", "Set-Cookie": cookie])
            case "/auth/password-login":
                return login(state.withLock { $0 }, request)
            case "/auth/native/token":
                return .json(token)
            case "/api/auth/me":
                return .json(me)
            default:
                return .empty(404)
            }
        }
    }

    @Test func passwordHappyPath() async throws {
        let transport = brokerTransport { state, _ in
            .json(#"{"ok":true,"next":"http://127.0.0.1:53111/callback?code=GW&state=\#(state)"}"#)
        }
        let account = try await AuthService(transport: transport)
            .signInWithPassword(server: testServer, provider: "basic", username: "tester", password: "s3cret")

        let requests = transport.requests
        #expect(requests.map(\.path) == ["/auth/native/authorize", "/auth/password-login", "/auth/native/token", "/api/auth/me"])

        let authorize = requests[0]
        #expect(authorize.method == "GET")
        #expect(!authorize.followRedirects)
        #expect(authorize.query["provider"] == "basic")
        #expect(authorize.query["code_challenge_method"] == "S256")
        #expect(authorize.query["redirect_uri"] == "http://127.0.0.1:53111/callback")
        let challenge = try #require(authorize.query["code_challenge"])
        #expect(challenge.count == 43)
        #expect(try #require(authorize.query["state"]).count >= 16)

        let login = requests[1]
        #expect(login.method == "POST")
        #expect(login.header("Cookie") == "hermes_session_pkce=pkce-cookie")
        #expect(login.header("Content-Type") == "application/json")
        #expect(login.json == .object([
            "provider": .string("basic"), "username": .string("tester"),
            "password": .string("s3cret"), "next": .string("")
        ]))

        let exchange = requests[2]
        #expect(exchange.method == "POST")
        #expect(exchange.json?["code"]?.stringValue == "GW")
        // PKCE: the verifier sent here must hash to the challenge sent at authorize time.
        let verifier = try #require(exchange.json?["code_verifier"]?.stringValue)
        #expect(PKCE.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) == challenge)

        #expect(requests[3].header("Authorization") == "Bearer AT")

        #expect(account.server == testServer)
        #expect(account.displayName == "Test User")
        guard case let .bearer(tokens) = account.credential else { Issue.record("expected bearer credential"); return }
        #expect(tokens.accessToken == "AT")
        #expect(tokens.refreshToken == "RT")
        #expect(tokens.expiresAt == Date(timeIntervalSince1970: 1793877246))
        #expect(tokens.provider == "basic")
        #expect(tokens.userID == "tester")
    }

    @Test(arguments: [
        (401, AuthError.invalidCredentials),
        (429, AuthError.rateLimited),
        (404, AuthError.unknownProvider),
        (503, AuthError.providerUnavailable("IdP down")),
    ])
    func passwordLoginFailuresMapToAuthErrors(status: Int, expected: AuthError) async {
        let transport = brokerTransport { _, _ in .json(status, #"{"detail":"IdP down"}"#) }
        await #expect(throws: expected) {
            try await AuthService(transport: transport)
                .signInWithPassword(server: testServer, provider: "basic", username: "u", password: "p")
        }
        #expect(transport.requests(path: "/auth/native/token").isEmpty)
    }

    @Test func unknownProviderAtAuthorizeIsReported() async {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"no such provider"}"#) }
        await #expect(throws: AuthError.unknownProvider) {
            try await AuthService(transport: transport)
                .signInWithPassword(server: testServer, provider: "nope", username: "u", password: "p")
        }
    }

    @Test func stateMismatchAbortsBeforeTokenExchange() async {
        let transport = brokerTransport { _, _ in
            .json(#"{"ok":true,"next":"http://127.0.0.1:53111/callback?code=GW&state=forged"}"#)
        }
        await #expect(throws: AuthError.stateMismatch) {
            try await AuthService(transport: transport)
                .signInWithPassword(server: testServer, provider: "basic", username: "u", password: "p")
        }
        #expect(transport.requests(path: "/auth/native/token").isEmpty)
    }

    @Test func missingPKCECookieIsAnError() async {
        let transport = FakeHTTPTransport { _ in .empty(302, headers: ["Location": "/login"]) }
        await #expect {
            try await AuthService(transport: transport)
                .signInWithPassword(server: testServer, provider: "basic", username: "u", password: "p")
        } throws: { error in
            if case .unexpected? = error as? AuthError { return true }
            return false
        }
    }

    @Test func rejectedAuthorizationCodeIsUnexpected() async {
        let state = Mutex("")
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/auth/native/authorize":
                state.withLock { $0 = request.query["state"] ?? "" }
                return .empty(302, headers: ["Set-Cookie": "hermes_session_pkce=c; Path=/"])
            case "/auth/password-login":
                return .json(#"{"ok":true,"next":"http://127.0.0.1:1/callback?code=old&state=\#(state.withLock { $0 })"}"#)
            default:
                return .json(400, #"{"detail":"invalid or expired code"}"#)
            }
        }
        await #expect(throws: AuthError.unexpected("invalid or expired code")) {
            try await AuthService(transport: transport)
                .signInWithPassword(server: testServer, provider: "basic", username: "u", password: "p")
        }
    }

    @Test func httpsCookiesWithHostPrefixAreReplayed() async throws {
        let state = Mutex("")
        let server = ServerAddress(baseURL: URL(string: "https://hermes.example.com")!)
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/auth/native/authorize":
                state.withLock { $0 = request.query["state"] ?? "" }
                return .empty(302, headers: ["Set-Cookie": "__Host-hermes_session_pkce=abc123; Path=/; Secure; HttpOnly"])
            case "/auth/password-login":
                return .json(#"{"next":"http://127.0.0.1:1/callback?code=c&state=\#(state.withLock { $0 })"}"#)
            case "/auth/native/token":
                return .json(#"{"access_token":"A"}"#)
            default:
                return .json(#"{"user_id":"u"}"#)
            }
        }
        let account = try await AuthService(transport: transport)
            .signInWithPassword(server: server, provider: "basic", username: "u", password: "p")
        #expect(transport.requests(path: "/auth/password-login").first?.header("Cookie") == "__Host-hermes_session_pkce=abc123")
        #expect(account.displayName == "u")  // falls back to the user id when the identity has no display name
    }

    // MARK: Session token & loopback

    @Test func sessionTokenIsValidatedWithBothHeaders() async throws {
        let me = meJSON
        let transport = FakeHTTPTransport { _ in .json(me) }
        let account = try await AuthService(transport: transport).signInWithSessionToken(server: testServer, token: "deploy-token")
        let request = try #require(transport.requests.first)
        #expect(request.path == "/api/auth/me")
        #expect(request.header("Authorization") == "Bearer deploy-token")
        #expect(request.header("X-Hermes-Session-Token") == "deploy-token")
        #expect(account.credential == .sessionToken("deploy-token"))
        #expect(account.displayName == "Test User")
    }

    @Test func rejectedSessionTokenIsInvalidCredentials() async {
        let transport = FakeHTTPTransport { _ in .json(401, #"{"error":"unauthenticated"}"#) }
        await #expect(throws: AuthError.invalidCredentials) {
            try await AuthService(transport: transport).signInWithSessionToken(server: testServer, token: "bad")
        }
    }

    @Test func connectWithoutSignInScrapesTheInjectedToken() async throws {
        let transport = FakeHTTPTransport { request in
            if request.path == "/" {
                return .html(#"<html><head><script>window.__HERMES_SESSION_TOKEN__="abc-123_XYZ";window.other=1</script></head></html>"#)
            }
            return .json(#"{"user_id":"local","provider":"loopback","display_name":null,"email":null}"#)
        }
        let account = try await AuthService(transport: transport).connectWithoutSignIn(server: testServer)
        let page = try #require(transport.requests.first)
        #expect(page.path == "/")
        #expect(page.followRedirects)
        let me = transport.requests(path: "/api/auth/me")[0]
        #expect(me.header("Authorization") == "Bearer abc-123_XYZ")
        #expect(me.header("X-Hermes-Session-Token") == "abc-123_XYZ")
        #expect(account.credential == .sessionToken("abc-123_XYZ"))
        #expect(account.displayName == "local")
    }

    @Test func connectWithoutSignInFailsWhenPageHasNoToken() async {
        let transport = FakeHTTPTransport { _ in .html("<html>nothing here</html>") }
        await #expect {
            try await AuthService(transport: transport).connectWithoutSignIn(server: testServer)
        } throws: { error in
            if case .unexpected? = error as? AuthError { return true }
            return false
        }
        #expect(transport.requests.count == 1)
    }

    // MARK: Browser flow (real loopback listener)

    /// Stands in for ASWebAuthenticationSession: "the user signs in" by having the browser hit the redirect URI.
    private struct SimulatedBrowser: BrowserAuthPresenting {
        enum Outcome: Sendable {
            case approve
            case forgedState
            case denied
            case userCancels
        }

        var outcome: Outcome

        func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable () async throws -> T) async throws -> T {
            if outcome == .userCancels { throw AuthError.cancelled }
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let redirect = try #require(items.first { $0.name == "redirect_uri" }?.value)
            let state = try #require(items.first { $0.name == "state" }?.value)
            var callback = URLComponents(string: redirect)!
            switch outcome {
            case .approve: callback.queryItems = [.init(name: "code", value: "BROWSER-CODE"), .init(name: "state", value: state)]
            case .forgedState: callback.queryItems = [.init(name: "code", value: "c"), .init(name: "state", value: "forged")]
            case .denied: callback.queryItems = [.init(name: "error", value: "access_denied"), .init(name: "state", value: state)]
            case .userCancels: break
            }
            let callbackURL = try #require(callback.url)
            async let delivered: Void = {
                let (_, response) = try await URLSession(configuration: .ephemeral).data(from: callbackURL)
                #expect((response as? HTTPURLResponse)?.statusCode == (outcome == .denied ? 400 : 200))
            }()
            let value = try await until()
            try await delivered
            return value
        }
    }

    private func browserTransport() -> FakeHTTPTransport {
        let me = meJSON
        let token = tokenJSON
        return FakeHTTPTransport { request in
            request.path == "/auth/native/token" ? .json(token) : .json(me)
        }
    }

    @Test func browserFlowReceivesTheCallbackOnTheLoopbackListener() async throws {
        let transport = browserTransport()
        let account = try await AuthService(transport: transport)
            .signInWithBrowser(server: testServer, provider: "nous", presenter: SimulatedBrowser(outcome: .approve))

        let exchange = try #require(transport.requests(path: "/auth/native/token").first)
        #expect(exchange.json?["code"]?.stringValue == "BROWSER-CODE")
        #expect(exchange.json?["code_verifier"]?.stringValue?.count == 43)
        #expect(account.displayName == "Test User")
        guard case let .bearer(tokens) = account.credential else { Issue.record("expected bearer credential"); return }
        #expect(tokens.accessToken == "AT")
    }

    @Test func browserFlowRejectsForgedState() async {
        let transport = browserTransport()
        await #expect(throws: AuthError.stateMismatch) {
            try await AuthService(transport: transport)
                .signInWithBrowser(server: testServer, provider: nil, presenter: SimulatedBrowser(outcome: .forgedState))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func browserFlowMapsProviderDenialAndUserCancellation() async {
        let service = AuthService(transport: browserTransport())
        await #expect(throws: AuthError.cancelled) {
            try await service.signInWithBrowser(server: testServer, provider: nil, presenter: SimulatedBrowser(outcome: .denied))
        }
        await #expect(throws: AuthError.cancelled) {
            try await service.signInWithBrowser(server: testServer, provider: nil, presenter: SimulatedBrowser(outcome: .userCancels))
        }
    }

    @Test func browserFlowOmitsProviderWhenServerShouldChoose() async throws {
        // The presenter never completes the sign-in; it only records the URL it was asked to show.
        let box = URLBox()
        let presenter = BoxPresenter(box: box)
        await #expect(throws: AuthError.cancelled) {
            try await AuthService(transport: browserTransport()).signInWithBrowser(server: testServer, provider: nil, presenter: presenter)
        }
        let url = try #require(box.value)
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) ?? []
        #expect(!names.contains("provider"))
        #expect(url.path == "/auth/native/authorize")
        #expect(names.contains("code_challenge"))
    }
}

private final class URLBox: Sendable {
    private let storage = Mutex<URL?>(nil)
    var value: URL? { storage.withLock { $0 } }
    func set(_ url: URL) { storage.withLock { $0 = url } }
}

private struct BoxPresenter: BrowserAuthPresenting {
    let box: URLBox
    func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable () async throws -> T) async throws -> T {
        box.set(url)
        throw AuthError.cancelled
    }
}
