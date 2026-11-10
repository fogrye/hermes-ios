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

/// Every `onProxySessionChange` the client reported, in order.
final class ProxyChanges: Sendable {
    private let storage = Mutex<[Bool]>([])
    var values: [Bool] { storage.withLock { $0 } }
    func record(_ lapsed: Bool) { storage.withLock { $0.append(lapsed) } }
}

private func makeClient(
    _ credential: Credential = bearer(),
    cookies: [ProxyCookie] = proxyCookies,
    store: (any AccountStoring)? = nil,
    expired: Counter = Counter(),
    changes: ProxyChanges = ProxyChanges(),
    transport: FakeHTTPTransport
) -> DashboardClient {
    DashboardClient(
        account: Account(server: server, credential: credential, displayName: "Tester", proxyCookies: cookies),
        store: store, transport: transport, now: { epoch },
        onProxySessionChange: { changes.record($0) }, onSessionExpired: { expired.increment() }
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
    @Test func aRedirectToTheProxyOriginLapsesTheProxySessionOnceAndKeepsTheAccount() async {
        let expired = Counter()
        let changes = ProxyChanges()
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        let client = makeClient(expired: expired, changes: changes, transport: transport)

        await #expect(throws: AuthError.proxySessionExpired) { try await client.me() }
        await #expect(throws: AuthError.proxySessionExpired) { try await client.status() }
        #expect(expired.value == 0, "the account is never signed out by the proxy")
        #expect(changes.values == [true], "the owner hears about one lapse, once")
        #expect(transport.requests.allSatisfy { !$0.followRedirects })
    }

    @Test func aHTMLChallengeOn401LapsesTheProxyWithoutTryingToRefresh() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in .html("<html>Unauthorized</html>", status: 401) }
        await #expect(throws: AuthError.proxySessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 0)
        // The request, then one silent re-check; a proxy 401 is not a Hermes token problem.
        #expect(transport.requests.map(\.path) == ["/api/auth/me", "/api/auth/me"])
    }

    @Test func htmlOnASuccessStatusLapsesTheProxyOfAProxiedAccount() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in .html("<html>Sign in</html>") }
        await #expect(throws: AuthError.proxySessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 0)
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

    @Test func aProxyRedirectOnTheRefreshRequestLapsesTheProxyNotTheAccount() async {
        let expired = Counter()
        let changes = ProxyChanges()
        let meCalls = Counter()
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" { return autheliaRedirect }
            meCalls.increment()
            return meCalls.value == 1 ? .json(401, #"{"error":"session_expired"}"#) : autheliaRedirect
        }
        await #expect(throws: AuthError.proxySessionExpired) {
            try await makeClient(expired: expired, changes: changes, transport: transport).me()
        }
        #expect(expired.value == 0)
        #expect(changes.values == [true])
    }

    @Test func aProxyRedirectOnTheWebSocketTicketLapsesTheProxy() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in autheliaRedirect }
        await #expect(throws: AuthError.proxySessionExpired) {
            try await makeClient(expired: expired, transport: transport).gatewayConnectionRequest()
        }
        #expect(expired.value == 0)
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

    @Test func aCoreCallRejectedAfterTheRefreshSignsTheAccountOut() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? refreshOK : .json(401, #"{"error":"unauthenticated"}"#)
        }
        await #expect(throws: AuthError.sessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 1)
    }

    @Test func aRefreshTheServerRejectsSignsTheAccountOut() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? .json(401, #"{"error":"invalid_grant"}"#) : .json(401, "{}")
        }
        await #expect(throws: AuthError.sessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 1)
    }
}

@Suite("DashboardClient behind a sign-in proxy: one side request failing")
struct ProxySideRequestTests {
    private let entry = FileEntry(name: "a.pdf", path: "/p/a.pdf", isDirectory: false, size: 2)

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("proxy-side-\(UUID().uuidString)")
    }

    /// The proxy redirects `route` only; the core API answers.
    private func proxyOnlyFor(_ route: String) -> FakeHTTPTransport {
        FakeHTTPTransport { request in request.path == route ? autheliaRedirect : meOK }
    }

    @Test func aDownloadTheProxyRedirectsFailsThatDownloadAndNothingElse() async throws {
        let expired = Counter()
        let changes = ProxyChanges()
        let transport = proxyOnlyFor("/api/files/download")
        let client = makeClient(expired: expired, changes: changes, transport: transport)
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        await #expect(throws: DashboardError.http(status: 302, detail: nil)) {
            _ = try await client.download(entry, into: directory) { _ in }
        }
        #expect(expired.value == 0)
        #expect(changes.values.isEmpty)
        _ = try await client.me()  // the account works on
        #expect(transport.requests.map(\.path) == ["/api/files/download", "/api/auth/me", "/api/auth/me"])
    }

    @Test func aPictureTheProxyRefusesWithHTMLFailsThatPictureOnly() async throws {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            request.path == "/api/media" ? .html("<html>Forbidden</html>", status: 403) : meOK
        }
        let client = makeClient(expired: expired, transport: transport)
        await #expect(throws: DashboardError.http(status: 403, detail: nil)) { _ = try await client.media(path: "/p/a.png") }
        #expect(expired.value == 0)
    }

    @Test func aSideEndpointAnswering401WhileTheCoreAPIAcceptsDoesNotSignOutOrRefresh() async throws {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            request.path == "/api/files/read" ? .json(401, #"{"detail":"Unauthorized"}"#) : meOK
        }
        let client = makeClient(expired: expired, transport: transport)
        await #expect(throws: DashboardError.http(status: 401, detail: "Unauthorized")) { _ = try await client.fileData(path: "/p/a.pdf") }
        #expect(expired.value == 0)
        #expect(transport.requests(path: "/auth/native/refresh").isEmpty, "a side 401 does not rotate the tokens")
    }

    @Test func aSideDownload401WhileTheCoreAPIAcceptsDoesNotSignOut() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            request.path == "/api/files/download" ? .json(401, #"{"detail":"ticket required"}"#) : meOK
        }
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: DashboardError.http(status: 401, detail: "ticket required")) {
            _ = try await makeClient(expired: expired, transport: transport).download(entry, into: directory) { _ in }
        }
        #expect(expired.value == 0)
    }

    @Test func aSideRequestRefusedWhileTheCoreAPIRejectsTooRefreshesAndThenSignsOut() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? refreshOK : .json(401, #"{"error":"unauthenticated"}"#)
        }
        await #expect(throws: AuthError.sessionExpired) {
            _ = try await makeClient(expired: expired, transport: transport).media(path: "/p/a.png")
        }
        #expect(expired.value == 1)
    }

    @Test func aSideRequestRefusedWhileTheProxyAnswersTheCoreAPILapsesTheProxy() async {
        let expired = Counter()
        let changes = ProxyChanges()
        let transport = FakeHTTPTransport { request in
            request.path == "/api/files/read" ? .json(401, "{}") : autheliaRedirect
        }
        await #expect(throws: AuthError.proxySessionExpired) {
            _ = try await makeClient(expired: expired, changes: changes, transport: transport).fileData(path: "/p/a.pdf")
        }
        #expect(expired.value == 0)
        #expect(changes.values == [true])
    }

    @Test func theSessionRecoversWhenTheProxyAnswersAsTheGatewayAgain() async throws {
        let changes = ProxyChanges()
        let lapsed = Counter()
        let transport = FakeHTTPTransport { _ in lapsed.value == 0 ? autheliaRedirect : meOK }
        let client = makeClient(changes: changes, transport: transport)
        await #expect(throws: AuthError.proxySessionExpired) { _ = try await client.me() }
        lapsed.increment()
        _ = try await client.me()
        #expect(changes.values == [true, false])
    }

    @Test func renewedProxyCookiesGoOutWithTheNextRequestAndAreStored() async throws {
        let account = Account(server: server, credential: bearer(), displayName: "Tester", proxyCookies: proxyCookies)
        let store = InMemoryAccountStore(account: account)
        let changes = ProxyChanges()
        let fresh = [ProxyCookie(name: "authelia_session", value: "FRESH", domain: ".kuvsh.pro", path: "/", isSecure: true)]
        let transport = FakeHTTPTransport { request in
            request.header("Cookie")?.contains("FRESH") == true ? meOK : autheliaRedirect
        }
        let client = makeClient(store: store, changes: changes, transport: transport)
        await #expect(throws: AuthError.proxySessionExpired) { _ = try await client.me() }

        await client.renewProxyCookies(fresh)
        _ = try await client.me()
        #expect(transport.requests.last?.header("Cookie") == "authelia_session=FRESH")
        #expect(try store.load()?.proxyCookies == fresh)
        #expect(changes.values == [true, false])
    }

    /// A check that was already running with the old cookies answers "challenged" after the user signed in again: that
    /// verdict is about the old cookies and must not bring the sign-in prompt back.
    @Test func aVerdictReachedWithTheOldCookiesDoesNotLapseRenewedOnes() async throws {
        let changes = ProxyChanges()
        let fresh = [ProxyCookie(name: "authelia_session", value: "FRESH", domain: ".kuvsh.pro", path: "/", isSecure: true)]
        let started = Latch()
        let release = Latch()
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/api/auth/me":
                if request.header("Cookie")?.contains("FRESH") == true { return meOK }
                await started.signal()
                await release.wait()
                return autheliaRedirect
            default:
                return autheliaRedirect
            }
        }
        let client = makeClient(changes: changes, transport: transport)
        let request = Task { _ = try await client.fileData(path: "/p/a.pdf") }
        await started.wait()  // the core check is out with the old cookies

        await client.renewProxyCookies(fresh)
        await release.signal()

        await #expect(throws: DashboardError.http(status: 302, detail: nil)) { try await request.value }
        #expect(changes.values.isEmpty, "the sign-in prompt stays away")
        #expect(transport.requests(path: "/api/auth/me").count == 2, "asked again with the new cookies")
        #expect(transport.requests(path: "/api/auth/me").last?.header("Cookie") == "authelia_session=FRESH")
    }
}

@Suite("DashboardClient behind a sign-in proxy: every side path carries the credentials")
struct ProxySidePathCredentialTests {
    @Test func downloadsUploadsListingsMediaAndTicketsAllSendTheBearerAndTheCookies() async throws {
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/api/files/upload", "/api/files/upload-stream", "/api/files/mkdir":
                .json(#"{"ok":true,"entry":{"name":"a","path":"/p/a","is_directory":false,"size":1}}"#)
            case "/api/files": .json(#"{"path":"/p","entries":[]}"#)
            case "/api/fs/read-text": .json(#"{"path":"/p/a","text":"x","truncated":false,"binary":false}"#)
            case "/api/fs/default-cwd": .json(#"{"cwd":"/p"}"#)
            case "/api/media", "/api/files/read": .json(#"{"data_url":"data:application/pdf;base64,QQ=="}"#)
            case "/api/audio/transcribe": .json(#"{"transcript":"hi"}"#)
            case "/api/auth/ws-ticket": .json(#"{"ticket":"T1"}"#)
            default: FakeHTTPTransport.Reply(status: 200, body: Data("ok".utf8))
            }
        }
        let client = makeClient(transport: transport)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("proxy-creds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let big = directory.appendingPathComponent("big.bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(count: 1024 * 1024 + 5).write(to: big)
        let small = directory.appendingPathComponent("small.bin")
        try Data(count: 10).write(to: small)

        _ = try await client.download(FileEntry(name: "a.pdf", path: "/p/a.pdf", isDirectory: false, size: 2), into: directory) { _ in }
        _ = try await client.download(FileEntry(name: "a.mp4", path: "/p/a.mp4", isDirectory: false, size: 2), into: directory) { _ in }
        _ = try await client.upload(fileAt: small, to: "/p/small.bin", overwrite: false) { _ in }
        _ = try await client.upload(fileAt: big, to: "/p/big.bin", overwrite: false) { _ in }
        _ = try await client.makeFolder(at: "/p/new")
        _ = try await client.listFiles(path: "/p")
        _ = try await client.defaultDirectory(profile: nil)
        _ = try await client.readText(path: "/p/a", profile: nil)
        _ = try await client.media(path: "/p/a.png")
        _ = try await client.fileData(path: "/p/a.pdf")
        _ = try await client.transcribe(audio: Data([1]), mimeType: "audio/m4a", profile: nil)
        _ = try await client.gatewayConnectionRequest()

        let paths = Set(transport.requests.map(\.path))
        #expect(paths.isSuperset(of: [
            "/api/files/download", "/api/files/stream", "/api/files/upload", "/api/files/upload-stream", "/api/files/mkdir", "/api/files",
            "/api/fs/default-cwd", "/api/fs/read-text", "/api/media", "/api/files/read", "/api/audio/transcribe", "/api/auth/ws-ticket",
        ]))
        for recorded in transport.requests {
            #expect(recorded.header("Cookie") == cookieHeader, "\(recorded.path) carries the proxy cookies")
            #expect(recorded.header("Authorization") == "Bearer OLD", "\(recorded.path) carries the bearer")
            #expect(!recorded.followRedirects, "\(recorded.path) never follows a redirect to the proxy")
            #expect(!(recorded.request.url?.absoluteString.contains("SESSION") ?? false))
        }
    }

    @Test func aSessionTokenAccountSendsBothTokenHeadersOnTransfersToo() async throws {
        let transport = FakeHTTPTransport { _ in FakeHTTPTransport.Reply(status: 200, body: Data("ok".utf8)) }
        let client = makeClient(.sessionToken("tok"), transport: transport)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("proxy-creds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await client.download(FileEntry(name: "a.pdf", path: "/p/a.pdf", isDirectory: false, size: 2), into: directory) { _ in }
        let request = try #require(transport.requests.first)
        #expect(request.header("Authorization") == "Bearer tok")
        #expect(request.header("X-Hermes-Session-Token") == "tok")
        #expect(request.header("Cookie") == cookieHeader)
    }
}
