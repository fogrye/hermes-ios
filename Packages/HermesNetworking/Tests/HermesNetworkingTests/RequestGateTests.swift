import Foundation
import HermesCore
import Testing

@testable import HermesNetworking

private func makeClient(
    _ credential: Credential = .sessionToken("tok"), transport: FakeHTTPTransport
) -> DashboardClient {
    DashboardClient(
        account: Account(server: testServer, credential: credential, displayName: "Tester"), store: nil,
        transport: transport, onSessionExpired: {}
    )
}

/// Once the session ended (`close()`), nothing reaches the server: not from a call made afterwards, and not from a task
/// that was started earlier and only gets to the client now.
@Suite("DashboardClient – closed for good")
struct RequestGateTests {
    @Test func everyCallAfterCloseFailsWithoutReachingTheTransport() async throws {
        let transport = FakeHTTPTransport { _ in .json("[]") }
        let client = makeClient(transport: transport)
        client.close()

        await #expect(throws: CancellationError.self) { _ = try await client.messages(sessionID: "s1", profile: nil) }
        await #expect(throws: CancellationError.self) { _ = try await client.listSessions(profile: nil, limit: 10, offset: 0) }
        await #expect(throws: CancellationError.self) { _ = try await client.cronJobs() }
        await #expect(throws: CancellationError.self) { _ = try await client.memoryEntries(profile: nil) }
        await #expect(throws: CancellationError.self) { try await client.deleteSession(sessionID: "s1", profile: nil) }
        #expect(transport.requests.isEmpty)
    }

    @Test func theSocketTicketIsNotMintedAfterClose() async {
        let bearer = Credential.bearer(TokenSet(
            accessToken: "T", refreshToken: "RT", expiresAt: Date.distantFuture, provider: "basic", userID: "tester"
        ))
        let transport = FakeHTTPTransport { _ in .json(#"{"ticket":"T1","ttl_seconds":30}"#) }
        let client = makeClient(bearer, transport: transport)
        client.close()
        await #expect(throws: CancellationError.self) { _ = try await client.gatewayConnectionRequest() }
        let open = makeClient(.sessionToken("tok"), transport: transport)
        open.close()
        await #expect(throws: CancellationError.self) { _ = try await open.gatewayConnectionRequest() }
        #expect(transport.requests.isEmpty)
    }

    @Test func aTaskStartedBeforeTheCloseButRunningAfterIsRefused() async throws {
        let transport = FakeHTTPTransport { _ in .json("[]") }
        let client = makeClient(transport: transport)
        let started = Latch()
        let release = Latch()
        let late = Task {
            await started.signal()
            await release.wait()
            return try await client.messages(sessionID: "s1", profile: nil)
        }
        await started.wait()
        client.close()
        await release.signal()
        await #expect(throws: CancellationError.self) { _ = try await late.value }
        #expect(transport.requests.isEmpty)
    }

    @Test func aTranscriptReadStopsAtTheNextPageOnceTheSessionEnded() async throws {
        let page =
            #"{"messages":[{"id":1,"role":"user","content":"a"},{"id":2,"role":"assistant","content":"b"}],"pagination":{"limit":2}}"#
        let box = ClientBox()
        let transport = FakeHTTPTransport { _ in
            box.client?.close()  // the session ends while the first page is on the wire
            return .json(page)
        }
        let client = makeClient(transport: transport)
        box.client = client
        await #expect(throws: CancellationError.self) { _ = try await client.messages(sessionID: "s1", profile: nil) }
        #expect(transport.requests.count == 1, "the second page is never asked for")
    }
}

private final class ClientBox: @unchecked Sendable { // guarded by: set once before the first request
    var client: DashboardClient?
}
