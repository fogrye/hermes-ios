import Foundation
import HermesCore
import Synchronization
import Testing

@testable import HermesNetworking

/// Real shape observed in front of hermes.kuvsh.pro: Authelia forward-auth answers every unauthenticated request with
/// `302 → https://auth.kuvsh.pro/?rd=<url>&rm=GET` and an HTML body.
private let proxiedServer = ServerAddress(baseURL: URL(string: "https://hermes.kuvsh.pro")!)
private let autheliaLocation = "https://auth.kuvsh.pro/?rd=https%3A%2F%2Fhermes.kuvsh.pro%2Fapi%2Fstatus&rm=GET"
private let autheliaRedirect = FakeHTTPTransport.Reply(
    status: 302, headers: ["Location": autheliaLocation, "Content-Type": "text/html; charset=utf-8"],
    body: Data(#"<a href="https://auth.kuvsh.pro/?rd=...">Found</a>."#.utf8)
)
private let sessionCookie = ProxyCookie(name: "authelia_session", value: "SESSION", domain: ".kuvsh.pro", path: "/", isSecure: true)
private let cookies = [sessionCookie]
private let statusJSON = #"{"version":"0.22.7","auth_required":true,"auth_providers":["basic"],"auth_flows":["native_pkce"]}"#
private let providersJSON = #"{"providers":[{"name":"basic","display_name":"Username & Password","supports_password":true}]}"#

@Suite("Sign-in proxy: discovery")
struct ProxyDiscoveryTests {
    @Test func redirectToAnotherOriginMeansASignInProxyAndIsNeverFollowed() async throws {
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        let discovery = try await AuthService(transport: transport).discover(proxiedServer)

        #expect(discovery.isBehindSignInProxy)
        #expect(discovery.proxyLoginURL?.absoluteString == autheliaLocation)
        #expect(discovery.proxyLoginURL?.host == "auth.kuvsh.pro")
        #expect(discovery.passwordProviders.isEmpty)
        #expect(transport.requests.map(\.path) == ["/api/status"], "no request to the proxy, no provider probing")
        #expect(transport.requests.allSatisfy { !$0.followRedirects && $0.header("Cookie") == nil && $0.header("Authorization") == nil })
    }

    /// What the real hermes.kuvsh.pro answers to `Accept: application/json`: 401, HTML, and the redirect target in `Location`.
    @Test func autheliaAnswersJSONRequestsWith401AndALocation() async throws {
        let transport = FakeHTTPTransport { _ in
            .html("<a href=\"\(autheliaLocation)\">Unauthorized</a>", status: 401, headers: ["Location": autheliaLocation])
        }
        let discovery = try await AuthService(transport: transport).discover(proxiedServer)
        #expect(discovery.isBehindSignInProxy)
        #expect(discovery.proxyLoginURL?.host == "auth.kuvsh.pro")
        #expect(transport.requests.map(\.path) == ["/api/status"])
    }

    @Test func htmlWhereJSONBelongsMeansASignInProxyToo() async throws {
        let transport = FakeHTTPTransport { _ in .html("<!doctype html><title>Sign in</title>") }
        let discovery = try await AuthService(transport: transport).discover(proxiedServer)
        #expect(discovery.isBehindSignInProxy)
        #expect(discovery.proxyLoginURL == nil)
    }

    @Test func aProxyTurningUpOnTheProvidersRequestIsRecognisedToo() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/api/status" ? .json(statusJSON) : .html("<html>login</html>", status: 401)
        }
        let discovery = try await AuthService(transport: transport).discover(proxiedServer)
        #expect(discovery.isBehindSignInProxy)
    }

    /// Hermes itself redirects within its own origin (`/login`); that is not a proxy.
    @Test func aRedirectWithinTheGatewayIsNotAProxy() async throws {
        let transport = FakeHTTPTransport { _ in .empty(302, headers: ["Location": "/login"]) }
        await #expect(throws: DashboardError.http(status: 302, detail: nil)) {
            try await AuthService(transport: transport).discover(proxiedServer)
        }
        let absolute = FakeHTTPTransport { _ in .empty(307, headers: ["Location": "https://hermes.kuvsh.pro/other"]) }
        await #expect(throws: DashboardError.http(status: 307, detail: nil)) {
            try await AuthService(transport: absolute).discover(proxiedServer)
        }
    }

    @Test func aPlainDashboardIsNotBehindAProxy() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/api/status" ? .json(statusJSON) : .json(providersJSON)
        }
        let discovery = try await AuthService(transport: transport).discover(proxiedServer)
        #expect(!discovery.isBehindSignInProxy)
        #expect(discovery.proxyLoginURL == nil)
        #expect(discovery.passwordProviders.map(\.name) == ["basic"])
    }

    @Test func discoveryThroughTheProxySendsTheCookiesAndSeesHermes() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/api/status" ? .json(statusJSON) : .json(providersJSON)
        }
        let service = AuthService(transport: transport).behindProxy(cookies)
        let discovery = try await service.discover(proxiedServer)

        #expect(!discovery.isBehindSignInProxy)
        #expect(discovery.passwordProviders.map(\.name) == ["basic"])
        #expect(transport.requests.map(\.path) == ["/api/status", "/api/auth/providers"])
        #expect(transport.requests.allSatisfy { $0.header("Cookie") == "authelia_session=SESSION" })
    }

    @Test func cookiesThatTheProxyStillRejectsLeaveTheGatewayBehindTheProxy() async throws {
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        let discovery = try await AuthService(transport: transport).behindProxy(cookies).discover(proxiedServer)
        #expect(discovery.isBehindSignInProxy)
    }
}

@Suite("Sign-in proxy: signInThroughProxy")
struct ProxySignInTests {
    private final class ScriptedPresenter: ProxyAuthPresenting {
        let result: Result<[ProxyCookie], any Error>
        /// Cookie sets the "web view" reports to `accepts` while the user signs in.
        let candidates: [[ProxyCookie]]
        let urls = Mutex<[URL]>([])
        let answers = Mutex<[Bool]>([])

        init(result: Result<[ProxyCookie], any Error>, candidates: [[ProxyCookie]] = []) {
            self.result = result
            self.candidates = candidates
        }

        func signIn(at url: URL, accepts: @escaping @Sendable ([ProxyCookie]) async -> Bool) async throws -> [ProxyCookie] {
            urls.withLock { $0.append(url) }
            for candidate in candidates {
                let answer = await accepts(candidate)
                answers.withLock { $0.append(answer) }
            }
            return try result.get()
        }

        func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable () async throws -> T) async throws -> T {
            try await until()
        }
    }

    /// While the user is still on the proxy's pages the gateway keeps redirecting; once the proxy's session cookie is
    /// there, it answers. `accepts` is how the web view learns that without guessing from URLs.
    @Test func theAcceptsProbeAsksTheGatewayWithEachCookieSet() async throws {
        let transport = FakeHTTPTransport { request in
            request.header("Cookie")?.contains("authelia_session=SESSION") == true ? .json(statusJSON) : autheliaRedirect
        }
        let anonymous = ProxyCookie(name: "authelia_session", value: "ANON", domain: ".kuvsh.pro", isSecure: true)
        let presenter = ScriptedPresenter(result: .success(cookies), candidates: [[], [anonymous], cookies])
        _ = try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)

        #expect(presenter.answers.withLock { $0 } == [false, false, true])
        #expect(transport.requests.map { $0.header("Cookie") } == [
            nil, "authelia_session=ANON", "authelia_session=SESSION", "authelia_session=SESSION",
        ], "three probes plus the final verification")
        #expect(transport.requests.allSatisfy { !$0.followRedirects })
    }

    @Test func aFailingProbeIsJustNo() async throws {
        let transport = FakeHTTPTransport { request in
            if request.header("Cookie") == nil { throw URLError(.notConnectedToInternet) }
            return .json(statusJSON)
        }
        let presenter = ScriptedPresenter(result: .success(cookies), candidates: [[]])
        _ = try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)
        #expect(presenter.answers.withLock { $0 } == [false])
    }

    @Test func loadsTheGatewayURLAndReturnsCookiesTheGatewayAccepts() async throws {
        let transport = FakeHTTPTransport { _ in .json(statusJSON) }
        let presenter = ScriptedPresenter(result: .success(cookies))
        let result = try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)

        #expect(result == cookies)
        #expect(presenter.urls.withLock { $0 } == [proxiedServer.baseURL])
        let probe = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(probe.path == "/api/status")
        #expect(probe.header("Cookie") == "authelia_session=SESSION")
        #expect(!probe.followRedirects)
    }

    @Test func aGatewayThatStillRedirectsRejectsTheCookies() async {
        let presenter = ScriptedPresenter(result: .success(cookies))
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        await #expect(throws: AuthError.proxySignInFailed) {
            try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)
        }
    }

    @Test func htmlInsteadOfJSONRejectsTheCookies() async {
        let presenter = ScriptedPresenter(result: .success(cookies))
        let transport = FakeHTTPTransport { _ in .html("<html>sign in</html>") }
        await #expect(throws: AuthError.proxySignInFailed) {
            try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)
        }
    }

    @Test func jsonThatIsNotAHermesStatusRejectsTheCookies() async {
        let presenter = ScriptedPresenter(result: .success(cookies))
        let transport = FakeHTTPTransport { _ in .json("[1,2,3]") }
        await #expect(throws: AuthError.proxySignInFailed) {
            try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)
        }
    }

    @Test func noCookiesAtAllRejectsTheSignIn() async {
        let presenter = ScriptedPresenter(result: .success([]))
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        await #expect(throws: AuthError.proxySignInFailed) {
            try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)
        }
    }

    @Test func cancellingTheSheetPropagatesAndSendsNothing() async {
        let presenter = ScriptedPresenter(result: .failure(AuthError.cancelled))
        let transport = FakeHTTPTransport { _ in .json(statusJSON) }
        await #expect(throws: AuthError.cancelled) {
            try await AuthService(transport: transport).signInThroughProxy(server: proxiedServer, presenter: presenter)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func plainHTTPToAPublicHostIsRefusedBeforeTheSheetOpens() async {
        let presenter = ScriptedPresenter(result: .success(cookies))
        let transport = FakeHTTPTransport { _ in .json(statusJSON) }
        let insecure = ServerAddress(baseURL: URL(string: "http://example.com")!)
        await #expect(throws: AuthError.insecureServer) {
            try await AuthService(transport: transport).signInThroughProxy(server: insecure, presenter: presenter)
        }
        #expect(presenter.urls.withLock { $0 }.isEmpty)
    }
}

@Suite("Sign-in proxy: cookies on every sign-in request")
struct ProxySignInFlowsTests {
    private let meJSON = #"{"user_id":"tester","display_name":"Test User"}"#
    private let tokenJSON = #"{"access_token":"AT","refresh_token":"RT","token_type":"Bearer","#
        + #""expires_at":1793877246,"provider":"basic","user_id":"tester"}"#

    private func brokerTransport() -> FakeHTTPTransport {
        let state = Mutex("")
        let me = meJSON
        let token = tokenJSON
        return FakeHTTPTransport { request in
            switch request.path {
            case "/auth/native/authorize":
                state.withLock { $0 = request.query["state"] ?? "" }
                let pkce = "__Host-hermes_session_pkce=PKCE; Path=/; Secure; HttpOnly"
                return .empty(302, headers: ["Location": "/login", "Set-Cookie": pkce])
            case "/auth/password-login":
                return .json(#"{"ok":true,"next":"http://127.0.0.1:53111/callback?code=GW&state=\#(state.withLock { $0 })"}"#)
            case "/auth/native/token": return .json(token)
            case "/api/auth/me": return .json(me)
            default: return .empty(404)
            }
        }
    }

    @Test func passwordFlowSendsTheProxyCookiesOnEveryRequestAndStoresThemInTheAccount() async throws {
        let transport = brokerTransport()
        let account = try await AuthService(transport: transport).behindProxy(cookies)
            .signInWithPassword(server: proxiedServer, provider: "basic", username: "tester", password: "pw")

        #expect(transport.requests.map(\.path) == ["/auth/native/authorize", "/auth/password-login", "/auth/native/token", "/api/auth/me"])
        let headers = transport.requests.map { $0.header("Cookie") }
        #expect(headers[0] == "authelia_session=SESSION")
        // The PKCE cookie the broker issued rides along with the proxy's.
        #expect(headers[1]?.contains("authelia_session=SESSION") == true)
        #expect(headers[1]?.contains("__Host-hermes_session_pkce=PKCE") == true)
        #expect(headers[2] == "authelia_session=SESSION")
        #expect(headers[3] == "authelia_session=SESSION")
        #expect(account.proxyCookies == cookies)
        #expect(account.credential == .bearer(TokenSet(
            accessToken: "AT", refreshToken: "RT", expiresAt: Date(timeIntervalSince1970: 1_793_877_246),
            provider: "basic", userID: "tester"
        )))
    }

    @Test func sessionTokenFlowSendsTheCookies() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"user_id":"local"}"#) }
        let account = try await AuthService(transport: transport).behindProxy(cookies)
            .signInWithSessionToken(server: proxiedServer, token: "tok")
        #expect(transport.requests.map { $0.header("Cookie") } == ["authelia_session=SESSION"])
        #expect(transport.requests.first?.header("Authorization") == "Bearer tok")
        #expect(account.proxyCookies == cookies)
    }

    @Test func gateOffScrapeSendsTheCookiesAndStoresThem() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/"
                ? .html(#"<script>window.__HERMES_SESSION_TOKEN__="SPA";</script>"#)
                : .json(#"{"user_id":"local"}"#)
        }
        let account = try await AuthService(transport: transport).behindProxy(cookies).connectWithoutSignIn(server: proxiedServer)

        #expect(transport.requests.map(\.path) == ["/", "/api/auth/me"])
        #expect(transport.requests.allSatisfy { $0.header("Cookie") == "authelia_session=SESSION" })
        #expect(account.credential == .sessionToken("SPA"))
        #expect(account.proxyCookies == cookies)
    }

    @Test func browserFlowExchangesTheCodeWithTheCookies() async throws {
        struct Browser: BrowserAuthPresenting {
            func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable () async throws -> T) async throws -> T {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let redirect = try #require(items.first { $0.name == "redirect_uri" }?.value)
                let state = try #require(items.first { $0.name == "state" }?.value)
                let callback = try #require(URL(string: "\(redirect)?code=GW&state=\(state)"))
                // The system browser hits the app's loopback listener after the user signed in.
                async let delivered: Void = {
                    _ = try await URLSession(configuration: .ephemeral).data(from: callback)
                }()
                let value = try await until()
                try await delivered
                return value
            }
        }
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/auth/native/token": .json(tokenJSON)
            case "/api/auth/me": .json(meJSON)
            default: .empty(404)
            }
        }
        let account = try await AuthService(transport: transport).behindProxy(cookies)
            .signInWithBrowser(server: proxiedServer, provider: "basic", presenter: Browser())

        #expect(transport.requests.map(\.path) == ["/auth/native/token", "/api/auth/me"])
        #expect(transport.requests.allSatisfy { $0.header("Cookie") == "authelia_session=SESSION" })
        #expect(account.proxyCookies == cookies)
    }

    @Test func anEmptyCookieListIsAPlainService() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"user_id":"local"}"#) }
        let account = try await AuthService(transport: transport).behindProxy([])
            .signInWithSessionToken(server: proxiedServer, token: "tok")
        #expect(transport.requests.first?.header("Cookie") == nil)
        #expect(account.proxyCookies.isEmpty)
    }

    @Test func cookiesForAnotherHostAreNeverSent() async throws {
        let foreign = [ProxyCookie(name: "x", value: "1", domain: ".example.org")]
        let transport = FakeHTTPTransport { _ in .json(#"{"user_id":"local"}"#) }
        _ = try await AuthService(transport: transport).behindProxy(foreign)
            .signInWithSessionToken(server: proxiedServer, token: "tok")
        #expect(transport.requests.first?.header("Cookie") == nil)
    }

    // MARK: Expiry while signing in

    @Test func theProxyRedirectingDuringSignInMeansItsSessionIsGone() async {
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        await #expect(throws: AuthError.sessionExpired) {
            try await AuthService(transport: transport).behindProxy(cookies)
                .signInWithPassword(server: proxiedServer, provider: "basic", username: "u", password: "p")
        }
        #expect(transport.requests.map(\.path) == ["/auth/native/authorize"], "the password is never sent to the proxy")
    }

    @Test func aHTMLChallengeOnTheTokenExchangeMeansItsSessionIsGone() async {
        let transport = FakeHTTPTransport { _ in .html("<html>sign in</html>", status: 401) }
        await #expect(throws: AuthError.sessionExpired) {
            try await AuthService(transport: transport).behindProxy(cookies)
                .signInWithSessionToken(server: proxiedServer, token: "tok")
        }
    }

    @Test func aGateOffScrapeThatEndsOnTheProxyOriginIsAChallenge() async {
        let transport = FakeHTTPTransport { _ in
            FakeHTTPTransport.Reply(
                status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>login</html>".utf8),
                finalURL: URL(string: "https://auth.kuvsh.pro/?rd=x")
            )
        }
        await #expect(throws: AuthError.sessionExpired) {
            try await AuthService(transport: transport).behindProxy(cookies).connectWithoutSignIn(server: proxiedServer)
        }
    }

    @Test func aGatewayWithoutProxyStillReportsAnUnreadableSPAPlainly() async {
        let transport = FakeHTTPTransport { _ in .html("<html>no token</html>") }
        await #expect {
            try await AuthService(transport: transport).connectWithoutSignIn(server: proxiedServer)
        } throws: { error in
            if case .unexpected? = error as? AuthError { return true }
            return false
        }
    }
}

@Suite("Sign-in proxy: credentials never cross origins")
struct ProxyRedirectTests {
    @Test func credentialHeaderListCoversEverythingTheClientSends() {
        #expect(Set(URLRequest.credentialHeaders) == ["Cookie", "Authorization", "X-Hermes-Session-Token"])
        // Every header `Credential` can produce must be stripped on a cross-origin hop.
        let produced = Set(Credential.sessionToken("t").authorizationHeaders.keys)
        #expect(produced.isSubset(of: Set(URLRequest.credentialHeaders)))
    }

    @Test func detectionTable() throws {
        let url = try #require(URL(string: "https://hermes.kuvsh.pro/api/status"))
        let html = Data("  <!doctype html>".utf8)
        let json = Data("{}".utf8)
        func detect(
            _ status: Int, _ headers: [String: String] = [:], body: Data = Data(), htmlSuccess: Bool = false
        ) throws -> ProxyChallenge? {
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            return ProxyChallenge.detect(response, data: body, requestURL: url, htmlSuccessIsChallenge: htmlSuccess)
        }

        // Redirects: only to another origin.
        #expect(try detect(302, ["Location": "https://auth.kuvsh.pro/"])?.location?.host == "auth.kuvsh.pro")
        #expect(try detect(303, ["Location": "//auth.kuvsh.pro/x"]) != nil)
        #expect(try detect(302, ["Location": "/login"]) == nil)
        #expect(try detect(302) == nil)
        // 401/403 with HTML is a proxy; with JSON it is Hermes.
        #expect(try detect(401, ["Content-Type": "text/html"], body: html) != nil)
        #expect(try detect(403, body: html) != nil, "sniffed from the body")
        #expect(try detect(401, ["Content-Type": "application/json"], body: json) == nil)
        // HTML on success only counts when asked to.
        #expect(try detect(200, ["Content-Type": "text/html"], body: html, htmlSuccess: true) != nil)
        #expect(try detect(200, ["Content-Type": "text/html"], body: html, htmlSuccess: false) == nil)
        #expect(try detect(200, ["Content-Type": "application/json"], body: json, htmlSuccess: true) == nil)
        // Server errors are just errors.
        #expect(try detect(502, ["Content-Type": "text/html"], body: html, htmlSuccess: true) == nil)
    }
}
