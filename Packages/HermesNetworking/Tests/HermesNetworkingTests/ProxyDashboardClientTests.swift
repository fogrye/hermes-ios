import Foundation
import HermesCore
import Synchronization
import Testing

@testable import HermesNetworking

private let server = ServerAddress(baseURL: URL(string: "https://hermes.kuvsh.pro")!)
private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
private let proxyCookies = [
    ProxyCookie(name: "authelia_session", value: "SESSION", domain: ".kuvsh.pro", path: "/", isSecure: true),
    ProxyCookie(name: "own", value: "OWN", domain: "hermes.kuvsh.pro", path: "/"),
]
private let cookieHeader = "authelia_session=SESSION; own=OWN"

private func bearer(refreshable: Bool = true) -> Credential {
    .bearer(TokenSet(
        accessToken: "OLD", refreshToken: refreshable ? "RT" : nil, expiresAt: epoch.addingTimeInterval(3600),
        provider: "basic", userID: "tester"
    ))
}

private func makeClient(
    _ credential: Credential = bearer(),
    cookies: [ProxyCookie] = proxyCookies,
    store: (any AccountStoring)? = nil,
    expired: Counter = Counter(),
    transport: FakeHTTPTransport
) -> DashboardClient {
    DashboardClient(
        account: Account(server: server, credential: credential, displayName: "Tester", proxyCookies: cookies),
        store: store, transport: transport, now: { epoch }, onSessionExpired: { expired.increment() }
    )
}

private let autheliaRedirect = FakeHTTPTransport.Reply(
    status: 302, headers: ["Location": "https://auth.kuvsh.pro/?rd=https%3A%2F%2Fhermes.kuvsh.pro%2Fapi%2Fauth%2Fme&rm=GET"],
    body: Data("<a>Found</a>".utf8)
)
private let meOK = FakeHTTPTransport.Reply.json(#"{"user_id":"tester","display_name":"Tester"}"#)
private let snapshotOK = FakeHTTPTransport.Reply.json(
    #"{"session_id":"s1","exists":true,"runtime_revision":0,"runtime_generation":0}"#
)
private let refreshOK = FakeHTTPTransport.Reply.json(
    #"{"access_token":"NEW","refresh_token":"RT2","token_type":"Bearer","expires_at":1800009999,"provider":"basic"}"#
)
private let sessionsOK = FakeHTTPTransport.Reply.json(#"{"sessions":[],"total":0}"#)

@Suite("DashboardClient behind a sign-in proxy: cookies")
struct ProxyDashboardCookieTests {
    @Test func everyRestRequestCarriesTheProxyCookies() async throws {
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/api/sessions": sessionsOK
            case "/api/sessions/s1/mutation-snapshot": snapshotOK
            default: meOK
            }
        }
        let client = makeClient(transport: transport)
        _ = try await client.me()
        _ = try await client.status()
        _ = try await client.listSessions(profile: nil, limit: 10, offset: 0)
        try await client.setPinned(true, sessionID: "s1", profile: nil)

        #expect(transport.requests.count >= 5)
        #expect(transport.requests.allSatisfy { $0.header("Cookie") == cookieHeader })
        #expect(transport.requests.allSatisfy { $0.header("Authorization") == "Bearer OLD" })
        #expect(transport.requests.allSatisfy { !$0.followRedirects })
    }

    @Test func cookiesNeverEndUpInTheURL() async throws {
        let transport = FakeHTTPTransport { _ in meOK }
        _ = try await makeClient(transport: transport).me()
        let url = try #require(transport.requests.first?.request.url?.absoluteString)
        #expect(!url.contains("SESSION"))
    }

    @Test func tokenRefreshCarriesTheProxyCookies() async throws {
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" {
                return refreshOK
            }
            return request.header("Authorization") == "Bearer OLD" ? .json(401, #"{"error":"session_expired"}"#) : meOK
        }
        _ = try await makeClient(transport: transport).me()

        let paths = transport.requests.map(\.path)
        #expect(paths == ["/api/auth/me", "/auth/native/refresh", "/api/auth/me"])
        #expect(transport.requests.allSatisfy { $0.header("Cookie") == cookieHeader })
        #expect(transport.requests[1].header("Authorization") == nil, "refresh never sends the stale bearer")
    }

    @Test func wsTicketAndTheUpgradeRequestCarryTheCookies() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ticket":"T1","ttl_seconds":30}"#) }
        let request = try await makeClient(transport: transport).gatewayConnectionRequest()

        #expect(transport.requests.map(\.path) == ["/api/auth/ws-ticket"])
        #expect(transport.requests[0].header("Cookie") == cookieHeader)
        #expect(request.url?.absoluteString == "wss://hermes.kuvsh.pro/api/ws?ticket=T1")
        #expect(request.value(forHTTPHeaderField: "Cookie") == cookieHeader, "secure cookie applies to wss")
    }

    @Test func sessionTokenAndGateOffAccountsGetTheCookiesOnTheUpgradeToo() async throws {
        let transport = FakeHTTPTransport { _ in .empty(500) }
        let tokenRequest = try await makeClient(.sessionToken("tok"), transport: transport).gatewayConnectionRequest()
        #expect(tokenRequest.url?.absoluteString == "wss://hermes.kuvsh.pro/api/ws?token=tok")
        #expect(tokenRequest.value(forHTTPHeaderField: "Cookie") == cookieHeader)

        let open = try await makeClient(Credential.none, transport: transport).gatewayConnectionRequest()
        #expect(open.url?.absoluteString == "wss://hermes.kuvsh.pro/api/ws")
        #expect(open.value(forHTTPHeaderField: "Cookie") == cookieHeader)
        #expect(transport.requests.isEmpty)
    }

    @Test func anAccountWithoutAProxySendsNoCookieHeader() async throws {
        let transport = FakeHTTPTransport { _ in meOK }
        let client = makeClient(cookies: [], transport: transport)
        _ = try await client.me()
        #expect(transport.requests.first?.header("Cookie") == nil)
    }

    @Test func refreshedTokensArePersistedTogetherWithTheCookies() async throws {
        let account = Account(server: server, credential: bearer(), displayName: "Tester", proxyCookies: proxyCookies)
        let store = InMemoryAccountStore(account: account)
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" {
                return refreshOK
            }
            return request.header("Authorization") == "Bearer OLD" ? .json(401, "{}") : meOK
        }
        _ = try await makeClient(store: store, transport: transport).me()

        let saved = try #require(try store.load())
        #expect(saved.proxyCookies == proxyCookies)
        guard case let .bearer(tokens) = saved.credential else {
            Issue.record("expected a bearer credential")
            return
        }
        #expect(tokens.accessToken == "NEW")
    }
}

@Suite("DashboardClient behind a sign-in proxy: expiry")
struct ProxyDashboardExpiryTests {
    @Test func aRedirectToTheProxyOriginExpiresTheSessionOnce() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        let client = makeClient(expired: expired, transport: transport)

        await #expect(throws: AuthError.sessionExpired) { try await client.me() }
        await #expect(throws: AuthError.sessionExpired) { try await client.status() }
        #expect(expired.value == 1, "onSessionExpired fires once")
        #expect(transport.requests.count == 1, "after expiry nothing more is sent")
        #expect(transport.requests.allSatisfy { !$0.followRedirects })
    }

    @Test func aHTMLChallengeOn401ExpiresTheSessionWithoutTryingToRefresh() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in .html("<html>Unauthorized</html>", status: 401) }
        await #expect(throws: AuthError.sessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 1)
        #expect(transport.requests.map(\.path) == ["/api/auth/me"], "a proxy 401 is not a Hermes token problem")
    }

    @Test func htmlOnASuccessStatusExpiresAProxiedAccount() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in .html("<html>Sign in</html>") }
        await #expect(throws: AuthError.sessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 1)
    }

    @Test func htmlOnASuccessStatusDoesNotSignOutAnAccountWithoutAProxy() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in .html("<html>SPA</html>") }
        await #expect {
            try await makeClient(cookies: [], expired: expired, transport: transport).me()
        } throws: { error in
            if case .decoding? = error as? DashboardError { return true }
            return false
        }
        #expect(expired.value == 0)
    }

    @Test func aProxyRedirectOnTheRefreshRequestExpiresTheSession() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? autheliaRedirect : .json(401, #"{"error":"session_expired"}"#)
        }
        await #expect(throws: AuthError.sessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 1)
        #expect(transport.requests.map(\.path) == ["/api/auth/me", "/auth/native/refresh"])
    }

    @Test func aProxyRedirectOnTheWebSocketTicketExpiresTheSession() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        await #expect(throws: AuthError.sessionExpired) {
            try await makeClient(expired: expired, transport: transport).gatewayConnectionRequest()
        }
        #expect(expired.value == 1)
    }

    @Test func aRedirectWithinTheGatewayIsNotAProxyChallenge() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in .empty(302, headers: ["Location": "/login"]) }
        await #expect(throws: DashboardError.http(status: 302, detail: nil)) {
            try await makeClient(expired: expired, transport: transport).me()
        }
        #expect(expired.value == 0)
    }

    @Test func aHermesJSON401StillTakesTheNormalRefreshPath() async throws {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" {
                return refreshOK
            }
            return request.header("Authorization") == "Bearer OLD" ? .json(401, #"{"error":"unauthenticated"}"#) : meOK
        }
        _ = try await makeClient(expired: expired, transport: transport).me()
        #expect(expired.value == 0)
    }
}
