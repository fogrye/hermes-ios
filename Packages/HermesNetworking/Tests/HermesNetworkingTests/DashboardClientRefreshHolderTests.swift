import Foundation
import HermesCore
import Synchronization
import Testing

@testable import HermesNetworking

private final class TestClock: Sendable {
    private let storage = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { storage.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { storage.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private func tokens(_ access: String = "OLD", refresh: String? = "RT", expiresAt: Date?) -> TokenSet {
    TokenSet(accessToken: access, refreshToken: refresh, expiresAt: expiresAt, provider: "basic", userID: "tester")
}

private func makeClient(
    _ set: TokenSet,
    clock: TestClock,
    store: (any AccountStoring)? = nil,
    expired: Counter = Counter(),
    renew: DashboardClient.TokenRenewal? = nil,
    transport: FakeHTTPTransport
) -> DashboardClient {
    DashboardClient(
        account: Account(server: testServer, credential: .bearer(set), displayName: "Tester"), store: store, transport: transport,
        now: { clock.now }, renewTokens: renew, onSessionExpired: { expired.increment() }
    )
}

private let meOK = FakeHTTPTransport.Reply.json(#"{"user_id":"tester","display_name":"Tester"}"#)
private let refreshOK = FakeHTTPTransport.Reply.json(
    #"{"access_token":"NEW","refresh_token":"RT2","token_type":"Bearer","expires_at":1800009999,"provider":"basic","user_id":"tester"}"#
)
private let refresh = "/auth/native/refresh"

@Suite("DashboardClient – a failing refresh backs off")
struct DashboardClientRefreshBackoffTests {
    @Test func requestsDuringABackoffDoNotReachTheRefreshEndpoint() async throws {
        let clock = TestClock()
        let transport = FakeHTTPTransport { $0.path == refresh ? .json(503, #"{"detail":"busy"}"#) : meOK }
        let client = makeClient(tokens(expiresAt: clock.now.addingTimeInterval(10)), clock: clock, transport: transport)
        for _ in 0..<6 { _ = try await client.me() }  // the access token is still good: each request goes out with it
        #expect(transport.requests(path: refresh).count == 1, "one refresh, not one per request")
        #expect(transport.requests(path: "/api/auth/me").count == 6)
    }

    @Test func theWaitDoublesFromTwoSecondsAndEndsAtFiveMinutes() async throws {
        let clock = TestClock()
        let transport = FakeHTTPTransport { $0.path == refresh ? .json(503, "{}") : meOK }
        let client = makeClient(tokens(expiresAt: clock.now.addingTimeInterval(10)), clock: clock, transport: transport)
        func attempts() -> Int { transport.requests(path: refresh).count }
        _ = try await client.me()
        #expect(attempts() == 1)
        clock.advance(1.9)
        _ = try await client.me()
        #expect(attempts() == 1, "still inside the first 2 s")
        clock.advance(0.2)
        _ = try await client.me()
        #expect(attempts() == 2)
        clock.advance(3.9)
        _ = try await client.me()
        #expect(attempts() == 2, "the second wait is 4 s")
        clock.advance(0.2)
        _ = try await client.me()
        #expect(attempts() == 3)
        for _ in 0..<12 {
            clock.advance(301)  // beyond the cap, whatever the doubling reached
            _ = try await client.me()
        }
        #expect(attempts() == 15, "a failing refresh is tried again after at most five minutes")
        clock.advance(299)
        _ = try await client.me()
        #expect(attempts() == 15, "and not before the cap has passed")
    }

    @Test func retryAfterIsHonouredAndNetworkFailuresBackOffToo() async throws {
        let clock = TestClock()
        let first = Counter()
        let transport = FakeHTTPTransport { request in
            guard request.path == refresh else { return meOK }
            if first.value == 0 { first.increment(); return .json(429, "{}", headers: ["Retry-After": "120"]) }
            throw URLError(.notConnectedToInternet)
        }
        let client = makeClient(tokens(expiresAt: clock.now.addingTimeInterval(10)), clock: clock, transport: transport)
        _ = try await client.me()
        clock.advance(100)
        _ = try await client.me()
        #expect(transport.requests(path: refresh).count == 1, "the server asked for 120 s")
        clock.advance(21)
        _ = try await client.me()
        #expect(transport.requests(path: refresh).count == 2)
        _ = try await client.me()
        _ = try await client.me()
        #expect(transport.requests(path: refresh).count == 2, "an unreachable server is not asked by every request either")
    }

    @Test func aRefusedTokenDuringABackoffGetsTheFailureWithoutAnotherRequest() async {
        let clock = TestClock()
        let transport = FakeHTTPTransport { $0.path == refresh ? .json(503, #"{"detail":"busy"}"#) : .json(401, "{}") }
        let expired = Counter()
        let client = makeClient(tokens(expiresAt: nil), clock: clock, expired: expired, transport: transport)
        for _ in 0..<4 {
            await #expect(throws: DashboardError.http(status: 503, detail: "busy")) { try await client.me() }
        }
        #expect(transport.requests(path: refresh).count == 1)
        #expect(expired.value == 0, "a 5xx says nothing about the grant")
    }

    @Test func aRefreshThatWorksEndsTheBackoff() async throws {
        let clock = TestClock()
        let answers = Counter()
        let transport = FakeHTTPTransport { request in
            guard request.path == refresh else { return meOK }
            answers.increment()
            return answers.value == 1 ? .json(503, "{}") : refreshOK
        }
        let client = makeClient(tokens(expiresAt: clock.now.addingTimeInterval(10)), clock: clock, transport: transport)
        _ = try await client.me()
        clock.advance(3)
        _ = try await client.me()
        #expect(transport.requests(path: refresh).count == 2)
        guard case let .bearer(held) = await client.account.credential else {
            Issue.record("no bearer")
            return
        }
        #expect(held.accessToken == "NEW" && held.refreshToken == "RT2")
    }

    @Test(arguments: [400, 401, 403])
    func aRejectedGrantStillSignsOutAtOnce(status: Int) async {
        let clock = TestClock()
        let transport = FakeHTTPTransport { $0.path == refresh ? .json(status, "{}") : .json(401, "{}") }
        let expired = Counter()
        await #expect(throws: AuthError.sessionExpired) {
            try await makeClient(tokens(expiresAt: nil), clock: clock, expired: expired, transport: transport).me()
        }
        #expect(expired.value == 1)
    }
}

@Suite("DashboardClient – one holder rotates the refresh grant")
struct DashboardClientSingleHolderTests {
    @Test func aHolderThatRenewsThroughItsOwnerNeverCallsTheRefreshEndpoint() async throws {
        let clock = TestClock()
        let asked = Mutex<[String]>([])
        let transport = FakeHTTPTransport { _ in meOK }
        let watch = makeClient(
            tokens("STALE", refresh: nil, expiresAt: clock.now.addingTimeInterval(20)), clock: clock,
            renew: { stale in
                asked.withLock { $0.append(stale.accessToken) }
                return tokens("FRESH", refresh: "LEAK", expiresAt: clock.now.addingTimeInterval(3600))
            },
            transport: transport
        )
        _ = try await watch.me()
        #expect(asked.withLock { $0 } == ["STALE"])
        #expect(transport.requests(path: refresh).isEmpty)
        #expect(transport.requests[0].header("Authorization") == "Bearer FRESH")
        guard case let .bearer(held) = await watch.account.credential else {
            Issue.record("no bearer")
            return
        }
        #expect(held.refreshToken == nil, "whatever the owner sends, the grant is not kept")
    }

    @Test func aRefusedTokenIsRenewedThroughTheOwnerAndTheRequestRepeated() async throws {
        let clock = TestClock()
        let transport = FakeHTTPTransport { $0.header("Authorization") == "Bearer FRESH" ? meOK : .json(401, "{}") }
        let expired = Counter()
        let watch = makeClient(
            tokens("STALE", refresh: nil, expiresAt: nil), clock: clock, expired: expired,
            renew: { _ in tokens("FRESH", refresh: nil, expiresAt: nil) }, transport: transport
        )
        _ = try await watch.me()
        #expect(expired.value == 0)
        #expect(transport.requests(path: refresh).isEmpty)
    }

    @Test func anOwnerThatCannotBeReachedKeepsTheSessionAndIsAskedAtBackoffPace() async throws {
        let clock = TestClock()
        let transport = FakeHTTPTransport { _ in .json(401, "{}") }
        let expired = Counter()
        let asked = Counter()
        let watch = makeClient(
            tokens("STALE", refresh: nil, expiresAt: nil), clock: clock, expired: expired,
            renew: { _ in asked.increment(); throw URLError(.notConnectedToInternet) }, transport: transport
        )
        for _ in 0..<5 { await #expect(throws: (any Error).self) { try await watch.me() } }
        #expect(asked.value == 1)
        #expect(expired.value == 0, "the phone being away does not sign the Watch out")
        #expect(transport.requests(path: refresh).isEmpty)
    }

    @Test func aHolderWithoutRefreshTokenAndWithoutAnOwnerNeverPostsARefresh() async {
        let clock = TestClock()
        let transport = FakeHTTPTransport { _ in .json(401, "{}") }
        let expired = Counter()
        await #expect(throws: AuthError.sessionExpired) {
            let set = tokens(refresh: nil, expiresAt: clock.now.addingTimeInterval(-5))
            _ = try await makeClient(set, clock: clock, expired: expired, transport: transport).me()
        }
        #expect(expired.value == 1)
        #expect(transport.requests(path: refresh).isEmpty)
    }

    @Test func theOwnerRefreshesOnceForAStaleTokenAndAnsweringAgainDoesNotRotateAgain() async throws {
        let clock = TestClock()
        let transport = FakeHTTPTransport { $0.path == refresh ? refreshOK : meOK }
        let phone = makeClient(tokens(expiresAt: clock.now.addingTimeInterval(3600)), clock: clock, transport: transport)
        let first = try await phone.tokens(replacing: "OLD")
        #expect(first.accessToken == "NEW")
        let second = try await phone.tokens(replacing: "OLD")
        #expect(second.accessToken == "NEW")
        #expect(transport.requests(path: refresh).count == 1, "the Watch asking twice with the same stale token rotates the grant once")
    }

    @Test func theOwnerKeepsAValidTokenForAHolderThatOnlyAsksAhead() async throws {
        let clock = TestClock()
        let transport = FakeHTTPTransport { $0.path == refresh ? refreshOK : meOK }
        let phone = makeClient(tokens(expiresAt: clock.now.addingTimeInterval(3600)), clock: clock, transport: transport)
        let given = try await phone.tokens(replacing: nil)
        #expect(given.accessToken == "OLD")
        #expect(transport.requests(path: refresh).isEmpty)
    }

    @Test func aNewerPushedTokenIsTakenAndAnOlderOneIgnored() async throws {
        let clock = TestClock()
        let transport = FakeHTTPTransport { _ in meOK }
        let watch = makeClient(
            tokens("A", refresh: nil, expiresAt: clock.now.addingTimeInterval(100)), clock: clock,
            renew: { _ in throw URLError(.notConnectedToInternet) }, transport: transport
        )
        await watch.adopt(newer: tokens("B", refresh: "LEAK", expiresAt: clock.now.addingTimeInterval(3000)))
        await watch.adopt(newer: tokens("C", refresh: nil, expiresAt: clock.now.addingTimeInterval(500)))
        guard case let .bearer(held) = await watch.account.credential else {
            Issue.record("no bearer")
            return
        }
        #expect(held.accessToken == "B" && held.refreshToken == nil)
    }
}
