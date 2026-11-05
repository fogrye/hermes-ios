import Foundation
import Testing
@testable import HermesCore

@Suite("Sign-in proxy cookies")
struct ProxyCookieTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let gateway = URL(string: "https://hermes.kuvsh.pro/api/status")!

    /// The shape Authelia issues: a parent-domain session cookie.
    private let session = ProxyCookie(name: "authelia_session", value: "S1", domain: ".kuvsh.pro", path: "/", isSecure: true)

    @Test func parentDomainCookieAppliesToTheGatewayAndItsSubdomains() {
        #expect(session.applies(to: gateway, now: now))
        #expect(session.applies(to: URL(string: "https://a.b.kuvsh.pro/x")!, now: now))
        #expect(session.applies(to: URL(string: "https://kuvsh.pro/")!, now: now))
        #expect(!session.applies(to: URL(string: "https://evilkuvsh.pro/")!, now: now), "suffix match must respect the dot")
        #expect(!session.applies(to: URL(string: "https://kuvsh.pro.evil.com/")!, now: now))
    }

    @Test func hostOnlyCookieDoesNotLeakToSiblingsOrChildren() {
        let hostOnly = ProxyCookie(name: "a", value: "1", domain: "hermes.kuvsh.pro")
        #expect(hostOnly.applies(to: gateway, now: now))
        #expect(!hostOnly.applies(to: URL(string: "https://auth.kuvsh.pro/")!, now: now))
        #expect(!hostOnly.applies(to: URL(string: "https://x.hermes.kuvsh.pro/")!, now: now))
    }

    @Test func secureCookiesStayOffPlainHTTPAndOnWebSockets() {
        #expect(!session.applies(to: URL(string: "http://hermes.kuvsh.pro/")!, now: now))
        #expect(!session.applies(to: URL(string: "ws://hermes.kuvsh.pro/api/ws")!, now: now))
        #expect(session.applies(to: URL(string: "wss://hermes.kuvsh.pro/api/ws?ticket=t")!, now: now))
    }

    @Test func expiredCookiesAreNotSent() {
        let stale = ProxyCookie(name: "a", value: "1", domain: ".kuvsh.pro", expiresAt: now.addingTimeInterval(-1))
        let fresh = ProxyCookie(name: "b", value: "2", domain: ".kuvsh.pro", expiresAt: now.addingTimeInterval(60))
        #expect(!stale.applies(to: gateway, now: now))
        #expect(fresh.applies(to: gateway, now: now))
    }

    @Test func pathsMatchOnSegmentBoundaries() {
        let scoped = ProxyCookie(name: "a", value: "1", domain: ".kuvsh.pro", path: "/hermes")
        #expect(scoped.applies(to: URL(string: "https://hermes.kuvsh.pro/hermes")!, now: now))
        #expect(scoped.applies(to: URL(string: "https://hermes.kuvsh.pro/hermes/api")!, now: now))
        #expect(!scoped.applies(to: URL(string: "https://hermes.kuvsh.pro/hermes-other")!, now: now))
        #expect(!scoped.applies(to: URL(string: "https://hermes.kuvsh.pro/")!, now: now))
    }

    @Test func headerValueJoinsMatchingCookiesLongestPathFirst() {
        let cookies = [
            ProxyCookie(name: "root", value: "1", domain: ".kuvsh.pro", path: "/"),
            ProxyCookie(name: "deep", value: "2", domain: ".kuvsh.pro", path: "/api"),
            ProxyCookie(name: "other", value: "3", domain: "auth.kuvsh.pro"),
        ]
        #expect(cookies.headerValue(for: gateway, now: now) == "deep=2; root=1")
        #expect([ProxyCookie]().headerValue(for: gateway, now: now) == nil)
        #expect(cookies.headerValue(for: URL(string: "https://example.org/")!, now: now) == nil)
    }

    @Test func attachingMergesWithAnExistingCookieHeader() {
        var request = URLRequest(url: URL(string: "https://hermes.kuvsh.pro/auth/password-login")!)
        request.setValue("hermes_session_pkce=P", forHTTPHeaderField: "Cookie")
        request.attachProxyCookies([session], now: now)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "hermes_session_pkce=P; authelia_session=S1")

        var plain = URLRequest(url: gateway)
        plain.attachProxyCookies([session], now: now)
        #expect(plain.value(forHTTPHeaderField: "Cookie") == "authelia_session=S1")

        var other = URLRequest(url: URL(string: "https://example.org/")!)
        other.attachProxyCookies([session], now: now)
        #expect(other.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func scopingKeepsOnlyCookiesThatCoverTheGatewayHost() {
        let cookies = [
            session,
            ProxyCookie(name: "own", value: "1", domain: "hermes.kuvsh.pro"),
            ProxyCookie(name: "auth", value: "2", domain: "auth.kuvsh.pro"),
            ProxyCookie(name: "foreign", value: "3", domain: ".example.org"),
        ]
        #expect(cookies.scoped(toHost: "hermes.kuvsh.pro").map(\.name) == ["authelia_session", "own"])
    }

    @Test func buildsFromAnHTTPCookie() throws {
        let cookie = try #require(HTTPCookie(properties: [
            .name: "authelia_session", .value: "S1", .domain: ".kuvsh.pro", .path: "/", .secure: "TRUE",
            .expires: now.addingTimeInterval(3600),
        ]))
        let converted = ProxyCookie(cookie)
        #expect(converted == ProxyCookie(
            name: "authelia_session", value: "S1", domain: ".kuvsh.pro", path: "/", isSecure: true,
            expiresAt: now.addingTimeInterval(3600)
        ))
    }

    @Test func descriptionNeverContainsTheValue() {
        #expect(!"\(session)".contains("S1"))
        #expect(!String(reflecting: session.description).contains("S1"))
    }
}

@Suite("Origins and sign-in progress")
struct ProxyOriginTests {
    @Test func sameOriginComparesSchemeHostAndEffectivePort() {
        let base = URL(string: "https://hermes.kuvsh.pro/a")!
        #expect(base.isSameOrigin(as: URL(string: "https://HERMES.kuvsh.pro:443/b?x=1")!))
        #expect(!base.isSameOrigin(as: URL(string: "https://auth.kuvsh.pro/")!))
        #expect(!base.isSameOrigin(as: URL(string: "http://hermes.kuvsh.pro/")!))
        #expect(!base.isSameOrigin(as: URL(string: "https://hermes.kuvsh.pro:8443/")!))
        #expect(URL(string: "wss://hermes.kuvsh.pro/api/ws")!.isSameOrigin(as: base))
    }

    @Test func signInIsOverOnlyBackOnAGatewayPageOutsideAuth() {
        let gateway = URL(string: "https://hermes.kuvsh.pro")!
        func returned(_ url: String?) -> Bool {
            ProxySignInProgress.hasReturned(to: gateway, current: url.flatMap(URL.init(string:)))
        }
        #expect(!returned(nil))
        #expect(!returned("https://auth.kuvsh.pro/?rd=https%3A%2F%2Fhermes.kuvsh.pro"))
        #expect(!returned("https://auth.kuvsh.pro/consent/openid/decision"))
        // Hermes' own sign-in endpoints still have work to do (the observed Authelia OIDC round trip ends at /auth/callback).
        #expect(!returned("https://hermes.kuvsh.pro/auth/callback?code=x&state=y"))
        #expect(!returned("https://hermes.kuvsh.pro/auth"))
        #expect(returned("https://hermes.kuvsh.pro/"))
        #expect(returned("https://hermes.kuvsh.pro/login"))
        #expect(returned("https://hermes.kuvsh.pro/authors"), "only /auth and /auth/… are sign-in endpoints")
    }

    @Test func theAuthPrefixIsRelativeToTheGatewaysPathPrefix() {
        let gateway = URL(string: "https://example.com/hermes")!
        #expect(!ProxySignInProgress.hasReturned(to: gateway, current: URL(string: "https://example.com/hermes/auth/callback")!))
        #expect(ProxySignInProgress.hasReturned(to: gateway, current: URL(string: "https://example.com/hermes/")!))
        #expect(ProxySignInProgress.hasReturned(to: gateway, current: URL(string: "https://example.com/hermes/chats")!))
    }

    @Test func hermesOwnSessionCookiesAreNotProxyCookies() {
        let cookies = [
            ProxyCookie(name: "authelia_session", value: "1", domain: ".kuvsh.pro"),
            ProxyCookie(name: "__Host-hermes_sso_attempt", value: "2", domain: "hermes.kuvsh.pro"),
            ProxyCookie(name: "__Host-hermes_session_pkce", value: "3", domain: "hermes.kuvsh.pro"),
            ProxyCookie(name: "hermes_session", value: "4", domain: "hermes.kuvsh.pro"),
            ProxyCookie(name: "__Secure-Hermes_x", value: "5", domain: "hermes.kuvsh.pro"),
            ProxyCookie(name: "CF_Authorization", value: "6", domain: "hermes.kuvsh.pro"),
            ProxyCookie(name: "other", value: "7", domain: "example.org"),
        ]
        #expect(cookies.proxyCookies(forGatewayHost: "hermes.kuvsh.pro").map(\.name) == ["authelia_session", "CF_Authorization"])
    }

    @Test func eachGatewayOriginGetsItsOwnStableDataStore() throws {
        let a = ProxyDataStoreID.identifier(for: try #require(URL(string: "https://hermes.kuvsh.pro")))
        #expect(a == ProxyDataStoreID.identifier(for: try #require(URL(string: "https://HERMES.kuvsh.pro:443/auth/native/authorize?x=1"))))
        #expect(a == ProxyDataStoreID.identifier(for: try #require(URL(string: "wss://hermes.kuvsh.pro/api/ws"))))
        #expect(a != ProxyDataStoreID.identifier(for: try #require(URL(string: "https://auth.kuvsh.pro"))))
        #expect(a != ProxyDataStoreID.identifier(for: try #require(URL(string: "http://hermes.kuvsh.pro"))))
        #expect(a != ProxyDataStoreID.identifier(for: try #require(URL(string: "https://hermes.kuvsh.pro:8443"))))
        #expect(a.uuidString.count == 36)
    }
}

@Suite("Account with proxy cookies")
struct AccountProxyTests {
    private let server = ServerAddress(baseURL: URL(string: "https://hermes.kuvsh.pro")!)
    private let cookies = [
        ProxyCookie(name: "authelia_session", value: "S1", domain: ".kuvsh.pro", path: "/", isSecure: true,
                    expiresAt: Date(timeIntervalSince1970: 1_800_003_600)),
        ProxyCookie(name: "own", value: "2", domain: "hermes.kuvsh.pro"),
    ]

    @Test func roundTripsThroughCodableWithCookies() throws {
        let account = Account(server: server, credential: .sessionToken("t"), displayName: "Tester", proxyCookies: cookies)
        let decoded = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(account))
        #expect(decoded == account)
        #expect(decoded.proxyCookies == cookies)
        #expect(decoded.isBehindSignInProxy)
    }

    /// Accounts stored by builds before proxy support must still load.
    @Test func decodesAnAccountStoredWithoutCookies() throws {
        let encodedServer = try JSONEncoder().encode(server)
        let encodedCredential = try JSONEncoder().encode(Credential.none)
        let json = try #require(String(data: encodedServer, encoding: .utf8))
        let credential = try #require(String(data: encodedCredential, encoding: .utf8))
        let stored = #"{"server":\#(json),"credential":\#(credential),"displayName":"Tester"}"#

        let decoded = try JSONDecoder().decode(Account.self, from: Data(stored.utf8))
        #expect(decoded.proxyCookies.isEmpty)
        #expect(!decoded.isBehindSignInProxy)
        #expect(decoded.displayName == "Tester")
    }

    @Test func discoveryBehindAProxyCarriesTheLoginURL() throws {
        let login = try #require(URL(string: "https://auth.kuvsh.pro/?rd=https%3A%2F%2Fhermes.kuvsh.pro%2F&rm=GET"))
        let discovery = AuthDiscovery.behindProxy(server: server, loginURL: login)
        #expect(discovery.isBehindSignInProxy)
        #expect(discovery.proxyLoginURL == login)
        #expect(AuthDiscovery.behindProxy(server: server, loginURL: nil).isBehindSignInProxy)

        let plain = AuthDiscovery(
            server: server,
            status: ServerStatus(version: nil, authRequired: true, authProviders: [], authFlows: [], gatewayRunning: nil),
            providers: []
        )
        #expect(!plain.isBehindSignInProxy)
        #expect(plain.proxyLoginURL == nil)
    }
}
