import Foundation
import HermesCore
import Synchronization
import Testing

@testable import HermesNetworking

final class Counter: Sendable {
    private let storage = Mutex(0)
    var value: Int { storage.withLock { $0 } }
    func increment() { storage.withLock { $0 += 1 } }
}

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func bearer(_ access: String = "OLD", refresh: String? = "RT", expiresIn: TimeInterval? = 3600) -> Credential {
    .bearer(TokenSet(accessToken: access, refreshToken: refresh, expiresAt: expiresIn.map { epoch.addingTimeInterval($0) },
                     provider: "basic", userID: "tester"))
}

private func makeClient(
    _ credential: Credential = bearer(),
    server: ServerAddress = testServer,
    store: (any AccountStoring)? = nil,
    expired: Counter = Counter(),
    transport: FakeHTTPTransport
) -> DashboardClient {
    DashboardClient(
        account: Account(server: server, credential: credential, displayName: "Tester"), store: store, transport: transport,
        now: { epoch }, onSessionExpired: { expired.increment() }
    )
}

private func seededStore() -> InMemoryAccountStore {
    InMemoryAccountStore(account: Account(server: testServer, credential: bearer(), displayName: "Tester"))
}

private let meOK = FakeHTTPTransport.Reply.json(#"{"user_id":"tester","display_name":"Tester"}"#)
private let refreshOK = FakeHTTPTransport.Reply.json(
    #"{"access_token":"NEW","refresh_token":"RT2","token_type":"Bearer","expires_at":1800009999,"provider":"basic","user_id":"tester"}"#
)

@Suite("DashboardClient – auth headers & refresh")
struct DashboardClientAuthTests {
    @Test func bearerCredentialSendsAuthorizationOnly() async throws {
        let transport = FakeHTTPTransport { _ in meOK }
        _ = try await makeClient(transport: transport).me()
        let request = try #require(transport.requests.first)
        #expect(request.header("Authorization") == "Bearer OLD")
        #expect(request.header("X-Hermes-Session-Token") == nil)
        #expect(request.header("Accept") == "application/json")
        #expect(request.request.timeoutInterval == 30)
        #expect(!request.followRedirects)
    }

    @Test func sessionTokenSendsBothHeaders() async throws {
        let transport = FakeHTTPTransport { _ in meOK }
        _ = try await makeClient(.sessionToken("tok"), transport: transport).me()
        let request = try #require(transport.requests.first)
        #expect(request.header("Authorization") == "Bearer tok")
        #expect(request.header("X-Hermes-Session-Token") == "tok")
    }

    @Test func noCredentialSendsNoAuthHeaders() async throws {
        let transport = FakeHTTPTransport { _ in meOK }
        _ = try await makeClient(Credential.none, transport: transport).me()
        let request = try #require(transport.requests.first)
        #expect(request.header("Authorization") == nil)
        #expect(request.header("X-Hermes-Session-Token") == nil)
    }

    @Test func concurrent401sShareOneRefresh() async throws {
        let unauthorized = Latch()
        let gate = Latch()
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" {
                await gate.wait()  // held until both callers have seen their 401
                return refreshOK
            }
            guard request.header("Authorization") == "Bearer OLD" else { return meOK }
            await unauthorized.signal()
            return .json(401, #"{"error":"session_expired"}"#)
        }
        let store = seededStore()
        let expired = Counter()
        let client = makeClient(store: store, expired: expired, transport: transport)

        let first = Task { try await client.me() }
        let second = Task { try await client.me() }
        await unauthorized.wait(for: 2)
        await gate.signal()
        let identities = try await [first.value, second.value]
        #expect(identities.map(\.userID) == ["tester", "tester"])

        let refreshes = transport.requests(path: "/auth/native/refresh")
        #expect(refreshes.count == 1)
        #expect(refreshes[0].method == "POST")
        #expect(refreshes[0].json == .object(["refresh_token": .string("RT"), "provider": .string("basic")]))
        #expect(refreshes[0].header("Authorization") == nil)

        let retries = transport.requests(path: "/api/auth/me").filter { $0.header("Authorization") == "Bearer NEW" }
        #expect(retries.count == 2)
        #expect(expired.value == 0)

        // The rotated tokens are persisted (the store still held the replaced token) and used from now on.
        let saved = try #require(try store.load())
        guard case let .bearer(tokens) = saved.credential else { Issue.record("expected bearer"); return }
        #expect(tokens.accessToken == "NEW")
        #expect(tokens.refreshToken == "RT2")
        #expect(tokens.expiresAt == Date(timeIntervalSince1970: 1800009999))
        #expect(saved.displayName == "Tester")
        let current = await client.account
        #expect(current == saved)

        _ = try await client.me()
        #expect(transport.requests(path: "/auth/native/refresh").count == 1)
    }

    @Test func refreshFailureExpiresTheSessionExactlyOnce() async throws {
        let unauthorized = Latch()
        let gate = Latch()
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" {
                await gate.wait()
                return .json(401, #"{"error":"session_expired"}"#)
            }
            await unauthorized.signal()
            return .json(401, #"{"error":"unauthenticated"}"#)
        }
        let expired = Counter()
        let client = makeClient(expired: expired, transport: transport)

        let first = Task { try await client.me() }
        let second = Task { try await client.me() }
        await unauthorized.wait(for: 2)
        await gate.signal()
        for call in [first, second] {
            await #expect(throws: AuthError.sessionExpired) { try await call.value }
        }
        #expect(expired.value == 1)
        #expect(transport.requests(path: "/auth/native/refresh").count == 1)

        let before = transport.requests.count
        await #expect(throws: AuthError.sessionExpired) { try await client.me() }
        #expect(transport.requests.count == before)  // a dead session does not hit the network again
        #expect(expired.value == 1)
    }

    @Test func refreshInFlightDuringSignOutDoesNotResurrectTheAccount() async throws {
        let refreshStarted = Latch()
        let gate = Latch()
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" {
                await refreshStarted.signal()
                await gate.wait()
                return refreshOK
            }
            return request.header("Authorization") == "Bearer OLD" ? .json(401, "{}") : meOK
        }
        let store = seededStore()
        let client = makeClient(store: store, transport: transport)

        let call = Task { try await client.me() }
        await refreshStarted.wait()
        try store.clear()  // the user signs out while the refresh is on the wire
        await gate.signal()

        #expect(try await call.value.userID == "tester")  // the in-flight request still completes in memory
        #expect(try store.load() == nil)
        guard case let .bearer(tokens) = await client.account.credential else { Issue.record("expected bearer"); return }
        #expect(tokens.accessToken == "NEW")
    }

    @Test func refreshDoesNotOverwriteADifferentStoredAccount() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? refreshOK : (request.header("Authorization") == "Bearer OLD" ? .json(401, "{}") : meOK)
        }
        let other = Account(server: testServer, credential: bearer("OTHER"), displayName: "Someone else")
        let store = InMemoryAccountStore(account: other)
        _ = try await makeClient(store: store, transport: transport).me()
        #expect(try store.load() == other)
    }

    @Test(arguments: [408, 409, 422, 429])
    func otherClientErrorsDuringRefreshDoNotSignOut(status: Int) async {
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? .json(status, #"{"detail":"nope"}"#) : .json(401, "{}")
        }
        let expired = Counter()
        await #expect(throws: DashboardError.http(status: status, detail: "nope")) {
            try await makeClient(expired: expired, transport: transport).me()
        }
        #expect(expired.value == 0)
    }

    @Test(arguments: [400, 401, 403])
    func definitiveRefreshRejectionSignsOut(status: Int) async {
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? .json(status, #"{"error":"x"}"#) : .json(401, "{}")
        }
        let expired = Counter()
        await #expect(throws: AuthError.sessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 1)
    }

    @Test func secondUnauthorizedAfterRefreshExpiresTheSession() async {
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? refreshOK : .json(401, #"{"error":"unauthenticated"}"#)
        }
        let expired = Counter()
        await #expect(throws: AuthError.sessionExpired) { try await makeClient(expired: expired, transport: transport).me() }
        #expect(expired.value == 1)
        #expect(transport.requests(path: "/auth/native/refresh").count == 1)
    }

    @Test func sessionTokenUnauthorizedExpiresWithoutRefreshAttempt() async {
        let transport = FakeHTTPTransport { _ in .json(401, #"{"error":"unauthenticated"}"#) }
        let expired = Counter()
        await #expect(throws: AuthError.sessionExpired) {
            try await makeClient(.sessionToken("t"), expired: expired, transport: transport).me()
        }
        #expect(expired.value == 1)
        #expect(transport.requests(path: "/auth/native/refresh").isEmpty)
    }

    @Test func tokenNearExpiryIsRefreshedBeforeTheRequest() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? refreshOK : meOK
        }
        let client = makeClient(bearer(expiresIn: 30), transport: transport)
        _ = try await client.me()
        #expect(transport.requests.map(\.path) == ["/auth/native/refresh", "/api/auth/me"])
        #expect(transport.requests[1].header("Authorization") == "Bearer NEW")
    }

    @Test func unreachableRefreshEndpointStillTriesTheCurrentToken() async throws {
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" { throw URLError(.timedOut) }
            return meOK
        }
        let expired = Counter()
        _ = try await makeClient(bearer(expiresIn: 10), expired: expired, transport: transport).me()
        #expect(transport.requests.map(\.path) == ["/auth/native/refresh", "/api/auth/me"])
        #expect(transport.requests[1].header("Authorization") == "Bearer OLD")
        #expect(expired.value == 0)
    }

    @Test func serverErrorDuringRefreshDoesNotSignOut() async {
        let transport = FakeHTTPTransport { request in
            request.path == "/auth/native/refresh" ? .json(503, #"{"detail":"busy"}"#) : .json(401, "{}")
        }
        let expired = Counter()
        await #expect(throws: DashboardError.http(status: 503, detail: "busy")) {
            try await makeClient(expired: expired, transport: transport).me()
        }
        #expect(expired.value == 0)
    }
}

@Suite("DashboardClient – reads")
struct DashboardClientReadTests {
    @Test func listSessionsQueryAndBackfilledPinnedRows() async throws {
        let transport = FakeHTTPTransport { _ in
            .json("""
            {"sessions":[{"id":"a","title":"A","pinned":true},{"id":"b","title":"B"},{"id":"old-pinned","title":"Old","pinned":true}],
             "total":9,"limit":2,"offset":0}
            """)
        }
        let page = try await makeClient(transport: transport).listSessions(profile: "work", limit: 2, offset: 0)
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/sessions")
        #expect(request.query == [
            "limit": "2", "offset": "0", "order": "recent", "archived": "exclude", "exclude_sources": "cron,cron_output",
            "profile": "work",
        ])
        // limit was 2, the server returned a third (pinned) row: nothing is trimmed.
        #expect(page.sessions.map(\.id) == ["a", "b", "old-pinned"])
        #expect(page.sessions.filter(\.pinned).count == 2)
        #expect(page.total == 9)
    }

    @Test func listSessionsWithoutProfileOmitsTheParameter() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"sessions":[]}"#) }
        let page = try await makeClient(transport: transport).listSessions(profile: nil, limit: 40, offset: 40)
        #expect(transport.requests[0].query["profile"] == nil)
        #expect(transport.requests[0].query["offset"] == "40")
        #expect(page == SessionPage(sessions: [], total: 0))
    }

    @Test func listingEveryProfileUsesTheMergedEndpointAndNormalizesTheDefaultProfile() async throws {
        let transport = FakeHTTPTransport { _ in
            .json("""
            {"sessions":[{"id":"d1","profile":"default","is_default_profile":true},
                         {"id":"s1","profile":"scout","is_default_profile":false}],
             "total":2,"profile_totals":{"default":1,"scout":1}}
            """)
        }
        let page = try await makeClient(transport: transport).listSessions(profile: ProfileScope.all, limit: 900, offset: 0)
        let request = try #require(transport.requests.first)
        #expect(request.path == "/api/profiles/sessions")
        #expect(request.query == [
            "limit": "500", "offset": "0", "order": "recent", "archived": "exclude", "exclude_sources": "cron,cron_output",
            "profile": "all",
        ])
        #expect(page.sessions.map(\.profile) == [nil, "scout"])
        #expect(page.total == 2)
    }

    @Test func listingEveryProfileFallsBackToTheOwnSessionsOnAHostWithoutTheEndpoint() async throws {
        let transport = FakeHTTPTransport { request in
            if request.path == "/api/profiles/sessions" { return .json(404, #"{"detail":"Not Found"}"#) }
            return .json(#"{"sessions":[{"id":"a"}],"total":1}"#)
        }
        let page = try await makeClient(transport: transport).listSessions(profile: ProfileScope.all, limit: 40, offset: 0)
        #expect(transport.requests.map(\.path) == ["/api/profiles/sessions", "/api/sessions"])
        #expect(transport.requests[1].query["profile"] == nil)
        #expect(page.sessions.map(\.id) == ["a"])
    }

    @Test func listProfilesReadsTheAgentsAndTheirLookOverHTTP() async throws {
        let transport = FakeHTTPTransport { _ in
            .json("""
            {"profiles":[
              {"name":"default","is_default":true,"model":"m1","display_name":"","ui_meta":{}},
              {"name":"ops","is_default":false,"display_name":"Ops",
               "ui_meta":{"hermes-bots":{"color":"#0a8","emoji":"O","hidden":false}}},
              {"display_name":"no name"}
            ],"unfinished_deletes":[]}
            """)
        }
        let bots = try await makeClient(transport: transport).listProfiles()
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/profiles")
        // A row without a name is left out, not the whole list.
        #expect(bots.map(\.name) == ["default", "ops"])
        #expect(bots[0].isDefault && bots[0].title == "Hermes" && bots[0].model == "m1")
        #expect(bots[1].title == "Ops")
        #expect(bots[1].meta?.color == "#0a8")
        #expect(bots[1].meta?.emoji == "O")
    }

    @Test func searchEncodesTheQuery() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"results":[{"id":"r1"}]}"#) }
        let results = try await makeClient(transport: transport).searchSessions(query: "c++ & more", profile: nil, limit: 20)
        #expect(results.map(\.id) == ["r1"])
        let request = transport.requests[0]
        #expect(request.path == "/api/sessions/search")
        #expect(request.query == ["q": "c++ & more", "limit": "20", "exclude_sources": "cron,cron_output"])
        #expect(request.request.url?.query?.contains("q=c%2B%2B%20%26%20more") == true)
    }

    @Test func messagesRequestAndDecoding() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"session_id":"s","messages":[{"id":1,"role":"user","content":"hi"},"#
                    + #"{"id":2,"role":"assistant","content":"yo"}],"#
                    + #""pagination":{"limit":500,"offset":0,"order":"oldest","returned":2}}"#
            )
        }
        let rows = try await makeClient(transport: transport).messages(sessionID: "s", profile: "default")
        #expect(rows.map(\.content) == ["hi", "yo"])
        #expect(transport.requests.count == 1)
        #expect(transport.requests[0].path == "/api/sessions/s/messages")
        #expect(transport.requests[0].query == ["profile": "default", "limit": "500", "order": "oldest"])
    }

    @Test func messagesFollowServerPagination() async throws {
        let transport = FakeHTTPTransport { request in
            switch request.query["offset"] {
            case nil:
                .json(
                    #"{"messages":[{"id":1,"role":"user","content":"a"},{"id":2,"role":"assistant","content":"b"}],"#
                        + #""pagination":{"limit":2}}"#
                )
            case "2": .json(#"{"messages":[{"id":3,"role":"user","content":"c"}],"pagination":{"limit":2}}"#)
            default: .json(#"{"messages":[]}"#)
            }
        }
        let rows = try await makeClient(transport: transport).messages(sessionID: "s", profile: nil)
        #expect(rows.map(\.content) == ["a", "b", "c"])
        #expect(transport.requests.map { $0.query["offset"] } == [nil, "2"])
    }

    @Test func statusAndModelInfo() async throws {
        let transport = FakeHTTPTransport { request in
            request.path == "/api/status"
                ? .json(#"{"version":"0.22.7","auth_required":true}"#)
                : .json(#"{"model":"anthropic/claude-opus-4.6","provider":"auto","effective_context_length":1000000}"#)
        }
        let client = makeClient(transport: transport)
        #expect(try await client.status().version == "0.22.7")
        let info = try await client.modelInfo(profile: "default")
        #expect(info == ModelInfo(model: "anthropic/claude-opus-4.6", provider: "auto", effectiveContextLength: 1_000_000))
        #expect(transport.requests[1].query == ["profile": "default"])
    }

    @Test func errorMapping() async throws {
        let notJSON = makeClient(transport: FakeHTTPTransport { _ in .json(#"{"unexpected":true}"#) })
        await #expect {
            try await notJSON.me()
        } throws: { error in
            if case .decoding? = error as? DashboardError { return true }
            return false
        }

        let failing = makeClient(transport: FakeHTTPTransport { _ in .json(500, #"{"detail":"kaboom"}"#) })
        await #expect(throws: DashboardError.http(status: 500, detail: "kaboom")) { try await failing.me() }

        let missing = makeClient(transport: FakeHTTPTransport { _ in .json(404, #"{"detail":"Not Found"}"#) })
        await #expect(throws: DashboardError.notFound) { try await missing.messages(sessionID: "x", profile: nil) }

        let offline = makeClient(transport: FakeHTTPTransport { _ in throw URLError(.notConnectedToInternet) })
        await #expect {
            try await offline.me()
        } throws: { error in
            if case .unreachable? = error as? DashboardError { return true }
            return false
        }
    }

    @Test func serverPathPrefixIsKept() async throws {
        let transport = FakeHTTPTransport { _ in meOK }
        let server = ServerAddress(baseURL: URL(string: "https://example.com/hermes")!)
        _ = try await makeClient(server: server, transport: transport).me()
        #expect(transport.requests[0].request.url?.absoluteString == "https://example.com/hermes/api/auth/me")
    }
}

@Suite("DashboardClient – fenced mutations")
struct DashboardClientMutationTests {
    private static let snapshotPath = "/api/sessions/s1/mutation-snapshot"

    private func snapshot(_ revision: Int, _ generation: Int, exists: Bool = true) -> FakeHTTPTransport.Reply {
        .json(#"{"session_id":"s1","exists":\#(exists),"runtime_revision":\#(revision),"runtime_generation":\#(generation)}"#)
    }

    @Test func pinSnapshotsThenPatchesWithTheFence() async throws {
        let transport = FakeHTTPTransport { request in
            request.method == "GET" ? snapshot(4, 2) : .json(#"{"ok":true,"revision":5}"#)
        }
        try await makeClient(transport: transport).setPinned(true, sessionID: "s1", profile: "work")

        let requests = transport.requests
        #expect(requests.map(\.method) == ["GET", "PATCH"])
        #expect(requests[0].path == Self.snapshotPath)
        #expect(requests[0].query == ["profile": "work"])

        let patch = requests[1]
        #expect(patch.path == "/api/sessions/s1")
        #expect(patch.header("Content-Type") == "application/json")
        let body = try #require(patch.json?.objectValue)
        #expect(Set(body.keys) == ["pinned", "profile", "request_id", "expected_revision", "expected_generation"])
        #expect(body["pinned"] == .bool(true))
        #expect(body["profile"] == .string("work"))
        #expect(body["expected_revision"] == .number(4))
        #expect(body["expected_generation"] == .number(2))
        #expect(UUID(uuidString: try #require(body["request_id"]?.stringValue)) != nil)
        // Integers stay integers on the wire.
        let patchBody = try #require(patch.request.httpBody)
        let raw = try #require(String(bytes: patchBody, encoding: .utf8))
        #expect(raw.contains(#""expected_revision":4"#) && !raw.contains("4.0"))
    }

    @Test func staleFenceIsRetriedOnceWithFreshSnapshot() async throws {
        let snapshots = Counter()
        let patches = Counter()
        let transport = FakeHTTPTransport { request in
            if request.method == "GET" {
                snapshots.increment()
                return snapshot(snapshots.value + 3, 0)  // 4, then 5
            }
            patches.increment()
            return patches.value == 1 ? .json(409, #"{"detail":"revision_conflict"}"#) : .json(#"{"ok":true}"#)
        }
        try await makeClient(transport: transport).setPinned(false, sessionID: "s1", profile: nil)

        let patchRequests = transport.requests.filter { $0.method == "PATCH" }
        #expect(patchRequests.count == 2)
        #expect(patchRequests[0].json?["expected_revision"] == .number(4))
        #expect(patchRequests[1].json?["expected_revision"] == .number(5))
        #expect(patchRequests[0].json?["request_id"] != patchRequests[1].json?["request_id"])
        #expect(patchRequests[0].json?["profile"] == nil)
    }

    @Test func persistentConflictSurfacesAfterOneRetry() async {
        let transport = FakeHTTPTransport { request in
            request.method == "GET" ? snapshot(1, 0) : .json(409, #"{"detail":"revision_conflict"}"#)
        }
        await #expect(throws: DashboardError.conflict("revision_conflict")) {
            try await makeClient(transport: transport).setUnread(true, sessionID: "s1", profile: nil)
        }
        #expect(transport.requests.filter { $0.method == "PATCH" }.count == 2)
    }

    @Test func identityRequiredConflictIsNotRetried() async {
        let transport = FakeHTTPTransport { request in
            request.method == "GET" ? snapshot(1, 0) : .json(409, #"{"detail":{"code":"mutation_identity_required"}}"#)
        }
        await #expect {
            try await makeClient(transport: transport).setPinned(true, sessionID: "s1", profile: nil)
        } throws: { error in
            if case .conflict? = error as? DashboardError { return true }
            return false
        }
        #expect(transport.requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func archivingAlsoUnpins() async throws {
        let transport = FakeHTTPTransport { request in request.method == "GET" ? snapshot(0, 0) : .json(#"{"ok":true}"#) }
        let client = makeClient(transport: transport)
        try await client.setArchived(true, sessionID: "s1", profile: nil)
        try await client.setArchived(false, sessionID: "s1", profile: nil)
        let patches = transport.requests.filter { $0.method == "PATCH" }
        #expect(patches[0].json?["archived"] == .bool(true))
        #expect(patches[0].json?["pinned"] == .bool(false))
        #expect(patches[1].json?["archived"] == .bool(false))
        #expect(patches[1].json?["pinned"] == nil)
    }

    @Test func renameSendsTitleAndEmptyClears() async throws {
        let transport = FakeHTTPTransport { request in request.method == "GET" ? snapshot(0, 0) : .json(#"{"ok":true}"#) }
        let client = makeClient(transport: transport)
        try await client.rename(sessionID: "s1", title: "New title", profile: nil)
        try await client.rename(sessionID: "s1", title: nil, profile: nil)
        let patches = transport.requests.filter { $0.method == "PATCH" }
        #expect(patches[0].json?["title"] == .string("New title"))
        #expect(patches[1].json?["title"] == .string(""))
    }

    @Test func patchOnMissingSessionIsNotFound() async {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"Session not found"}"#) }
        await #expect(throws: DashboardError.notFound) {
            try await makeClient(transport: transport).setPinned(true, sessionID: "s1", profile: nil)
        }
    }

    @Test func deleteCarriesTheFenceInTheQuery() async throws {
        let transport = FakeHTTPTransport { request in request.method == "GET" ? snapshot(12, 8) : .json(#"{"ok":true}"#) }
        try await makeClient(transport: transport).deleteSession(sessionID: "s1", profile: "work")
        let delete = try #require(transport.requests.last)
        #expect(delete.method == "DELETE")
        #expect(delete.path == "/api/sessions/s1")
        #expect(delete.request.httpBody == nil)
        #expect(delete.query["profile"] == "work")
        #expect(delete.query["expected_revision"] == "12")
        #expect(delete.query["expected_generation"] == "8")
        #expect(UUID(uuidString: delete.query["request_id"] ?? "") != nil)
    }

    @Test func deletingAnAlreadyDeletedSessionSucceeds() async throws {
        // 404 from the DELETE itself …
        let lateDelete = FakeHTTPTransport { request in request.method == "GET" ? snapshot(1, 0) : .json(404, #"{"detail":"gone"}"#) }
        try await makeClient(transport: lateDelete).deleteSession(sessionID: "s1", profile: nil)
        // … 404 from the snapshot …
        let noSnapshot = FakeHTTPTransport { _ in .json(404, #"{"detail":"gone"}"#) }
        try await makeClient(transport: noSnapshot).deleteSession(sessionID: "s1", profile: nil)
        // … and a snapshot saying the session does not exist (no DELETE is sent).
        let absent = FakeHTTPTransport { _ in snapshot(0, 0, exists: false) }
        try await makeClient(transport: absent).deleteSession(sessionID: "s1", profile: nil)
        #expect(absent.requests.map(\.method) == ["GET"])
    }

    @Test func otherDeleteFailuresPropagate() async {
        let transport = FakeHTTPTransport { request in request.method == "GET" ? snapshot(1, 0) : .json(500, #"{"detail":"disk"}"#) }
        await #expect(throws: DashboardError.http(status: 500, detail: "disk")) {
            try await makeClient(transport: transport).deleteSession(sessionID: "s1", profile: nil)
        }
    }
}

@Suite("DashboardClient – media, transcription, gateway")
struct DashboardClientMediaTests {
    @Test func mediaDecodesTheDataURL() async throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF])
        let transport = FakeHTTPTransport { _ in .json(#"{"data_url":"data:image/png;base64,\#(bytes.base64EncodedString())"}"#) }
        let data = try await makeClient(transport: transport).media(path: "/Users/x/My Pics/a+b.png")
        #expect(data == bytes)
        #expect(transport.requests[0].path == "/api/media")
        #expect(transport.requests[0].query["path"] == "/Users/x/My Pics/a+b.png")
        #expect(transport.requests[0].request.url?.query?.contains("a%2Bb.png") == true)
    }

    @Test func malformedMediaIsADecodingError() async {
        let transport = FakeHTTPTransport { _ in .json(#"{"data_url":"not a data url"}"#) }
        await #expect {
            try await makeClient(transport: transport).media(path: "/x.png")
        } throws: { error in
            if case .decoding? = error as? DashboardError { return true }
            return false
        }
    }

    @Test func missingMediaIsNotFound() async {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"File not found"}"#) }
        await #expect(throws: DashboardError.notFound) { try await makeClient(transport: transport).media(path: "/nope.png") }
    }

    @Test func anotherAgentsImageIsReadThroughTheFileSystemRoute() async throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        let transport = FakeHTTPTransport { request in
            request.path == "/api/media"
                ? .json(403, #"{"detail":"Path outside media roots"}"#)
                : .json(#"{"dataUrl":"data:image/png;base64,\#(bytes.base64EncodedString())"}"#)
        }
        let path = "/home/u/.hermes/profiles/scout/images/upload_1.png"
        let data = try await makeClient(transport: transport).media(path: path)
        #expect(data == bytes)
        #expect(transport.requests.map(\.path) == ["/api/media", "/api/fs/read-data-url"])
        #expect(transport.requests[1].query["path"] == path)
        #expect(transport.requests[1].query["profile"] == "scout")
    }

    @Test func aRefusedPathOutsideAnAgentFolderIsReadWithoutProfile() async throws {
        let bytes = Data([1, 2, 3])
        let transport = FakeHTTPTransport { request in
            request.path == "/api/media" ? .json(415, #"{"detail":"Unsupported media type"}"#)
                : .json(#"{"dataUrl":"data:image/webp;base64,\#(bytes.base64EncodedString())"}"#)
        }
        #expect(try await makeClient(transport: transport).media(path: "/srv/shots/a.webp") == bytes)
        #expect(transport.requests[1].query["profile"] == nil)
    }

    @Test func whenTheFallbackFailsToo403IsTheError() async {
        let transport = FakeHTTPTransport { _ in .json(403, #"{"detail":"Path outside media roots"}"#) }
        await #expect(throws: DashboardError.http(status: 403, detail: "Path outside media roots")) {
            try await makeClient(transport: transport).media(path: "/x/profiles/a/images/p.png")
        }
    }

    @Test func theAgentOfAnImagePathComesFromItsFolder() {
        #expect(DashboardClient.profile(ofImagePath: "/h/.hermes/profiles/scout/images/a.png") == "scout")
        #expect(DashboardClient.profile(ofImagePath: "/h/.hermes/images/a.png") == nil)
        #expect(DashboardClient.profile(ofImagePath: "/h/profiles/scout/cache/a.png") == nil)
    }

    @Test func transcribePostsADataURL() async throws {
        let audio = Data("fake-m4a".utf8)
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"transcript":"hello there","provider":"whisper"}"#) }
        let text = try await makeClient(transport: transport).transcribe(audio: audio, mimeType: "audio/mp4", profile: "work")
        #expect(text == "hello there")
        let request = transport.requests[0]
        #expect(request.method == "POST")
        #expect(request.path == "/api/audio/transcribe")
        #expect(request.query == ["profile": "work"])
        #expect(request.request.timeoutInterval == 120)
        #expect(request.json?["mime_type"]?.stringValue == "audio/mp4")
        #expect(request.json?["data_url"]?.stringValue == "data:audio/mp4;base64,\(audio.base64EncodedString())")
    }

    @Test func missingSTTProviderMapsToTranscriptionUnavailable() async {
        let detail = "No STT provider available. Configure one in settings."
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"\#(detail)"}"#) }
        await #expect(throws: DashboardError.transcriptionUnavailable(detail)) {
            try await makeClient(transport: transport).transcribe(audio: Data([1]), mimeType: "audio/mp4", profile: nil)
        }
    }

    @Test func otherTranscriptionFailuresStayHTTPErrors() async {
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"Audio too short"}"#) }
        await #expect(throws: DashboardError.http(status: 400, detail: "Audio too short")) {
            try await makeClient(transport: transport).transcribe(audio: Data([1]), mimeType: "audio/mp4", profile: nil)
        }
    }

    @Test func bearerGatewayURLUsesAFreshTicket() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ticket":"T+1/x","ttl_seconds":30}"#) }
        let client = makeClient(transport: transport)
        let url = try await client.gatewayConnectionURL()
        #expect(url.absoluteString == "ws://127.0.0.1:9119/api/ws?ticket=T%2B1/x")
        #expect(transport.requests[0].method == "POST")
        #expect(transport.requests[0].path == "/api/auth/ws-ticket")
        #expect(transport.requests[0].header("Authorization") == "Bearer OLD")
        _ = try await client.gatewayConnectionURL()
        #expect(transport.requests.count == 2)  // tickets are single use: one mint per connection attempt
    }

    @Test func sessionTokenGatewayURLCarriesTheToken() async throws {
        let transport = FakeHTTPTransport { _ in .empty(500) }
        let server = ServerAddress(baseURL: URL(string: "https://hermes.example.com/p")!)
        let url = try await makeClient(.sessionToken("a&b"), server: server, transport: transport).gatewayConnectionURL()
        #expect(url.absoluteString == "wss://hermes.example.com/p/api/ws?token=a%26b")
        #expect(transport.requests.isEmpty)
    }

    @Test func loopbackGatewayURLHasNoQuery() async throws {
        let transport = FakeHTTPTransport { _ in .empty(500) }
        let url = try await makeClient(Credential.none, transport: transport).gatewayConnectionURL()
        #expect(url.absoluteString == "ws://127.0.0.1:9119/api/ws")
        #expect(transport.requests.isEmpty)
    }
}
