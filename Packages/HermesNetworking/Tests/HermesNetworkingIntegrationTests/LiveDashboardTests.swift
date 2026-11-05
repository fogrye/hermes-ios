import Foundation
import HermesCore
import Synchronization
import Testing

@testable import HermesNetworking

/// One password sign-in per test run, shared by every test (the dashboard rate-limits `/auth/password-login`).
private enum LiveSession {
    struct Context: Sendable {
        var configuration: LiveDashboardConfiguration
        var server: ServerAddress
        var account: Account
        var client: DashboardClient
        var expiredCount: Counter
    }

    static let shared = Task<Context, any Error> { try await signIn() }

    static func signIn() async throws -> Context {
        let configuration = try #require(LiveDashboardConfiguration.current)
        let server = try ServerAddress.parse(configuration.baseURL)
        let account = try await AuthService().signInWithPassword(
            server: server, provider: "basic", username: configuration.username, password: configuration.password
        )
        let expired = Counter()
        let client = DashboardClient(account: account, store: InMemoryAccountStore(), onSessionExpired: { expired.increment() })
        return Context(configuration: configuration, server: server, account: account, client: client, expiredCount: expired)
    }
}

private final class Counter: Sendable {
    private let storage = Mutex(0)
    var value: Int { storage.withLock { $0 } }
    func increment() { storage.withLock { $0 += 1 } }
}

@Suite(
    "Live dashboard",
    .serialized,
    .enabled(if: LiveDashboardConfiguration.current != nil, "set HERMES_LIVE_URL (+ HERMES_LIVE_USERNAME / HERMES_LIVE_PASSWORD) to run")
)
struct LiveDashboardTests {
    @Test func discoveryDescribesTheGatedDashboard() async throws {
        let context = try await LiveSession.shared.value
        let discovery = try await AuthService().discover(context.server)
        #expect(discovery.requiresSignIn)
        #expect(discovery.status.version?.isEmpty == false)
        #expect(discovery.passwordProviders.contains { $0.name == "basic" })
        #expect(discovery.status.authFlows.contains("native_pkce"))
    }

    @Test func passwordSignInYieldsAValidatedBearerAccount() async throws {
        let context = try await LiveSession.shared.value
        guard case let .bearer(tokens) = context.account.credential else {
            Issue.record("expected a bearer credential")
            return
        }
        #expect(!tokens.accessToken.isEmpty)
        #expect(tokens.refreshToken?.isEmpty == false)
        #expect(tokens.expiresAt.map { $0 > Date() } == true)
        #expect(tokens.userID == context.configuration.username)
        #expect(context.account.displayName?.isEmpty == false)
    }

    @Test func meAndStatus() async throws {
        let context = try await LiveSession.shared.value
        let identity = try await context.client.me()
        #expect(identity.userID == context.configuration.username)
        let status = try await context.client.status()
        #expect(status.authRequired)
        #expect(status.version?.isEmpty == false)
    }

    @Test func modelInfoIsReadable() async throws {
        let context = try await LiveSession.shared.value
        let info = try await context.client.modelInfo(profile: nil)
        #expect(info.model?.isEmpty == false)
    }

    @Test func listSessionsAndReadTheFirstTranscript() async throws {
        let context = try await LiveSession.shared.value
        let page = try await context.client.listSessions(profile: nil, limit: 40, offset: 0)
        #expect(!page.sessions.isEmpty)
        #expect(page.sessions.allSatisfy { !$0.id.isEmpty && !$0.archived })
        #expect(page.total >= page.sessions.count || page.sessions.contains(where: \.pinned))

        let first = try #require(page.sessions.first)
        let rows = try await context.client.messages(sessionID: first.id, profile: first.profile)
        if first.messageCount > 0 {
            #expect(!rows.isEmpty)
            #expect(rows.first?.timestamp != nil)
        }
        // Oldest first.
        let stamps = rows.compactMap(\.timestamp)
        #expect(stamps == stamps.sorted())
    }

    /// Search is full-text over message content, so a common title word can saturate `limit` with other sessions.
    /// Check that a word from a real title finds something and that a query nothing contains finds nothing.
    @Test func searchMatchesContentAndFiltersNonMatches() async throws {
        let context = try await LiveSession.shared.value
        let page = try await context.client.listSessions(profile: nil, limit: 40, offset: 0)
        let titled = try #require(page.sessions.first { $0.title?.isEmpty == false })
        let word = try #require(titled.title?.split(separator: " ").first.map(String.init))
        let results = try await context.client.searchSessions(query: word, profile: nil, limit: 20)
        #expect(!results.isEmpty)
        #expect(results.allSatisfy { !$0.id.isEmpty })

        let nonsense = "zq" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let none = try await context.client.searchSessions(query: nonsense, profile: nil, limit: 20)
        #expect(none.isEmpty)
    }

    @Test func pinThenUnpinRoundTripRestoresState() async throws {
        let context = try await LiveSession.shared.value
        let client = context.client
        let page = try await client.listSessions(profile: nil, limit: 100, offset: 0)
        let target = try #require(page.sessions.first { !$0.archived && !$0.hidden })
        let original = target.pinned

        func pinned() async throws -> Bool? {
            try await client.listSessions(profile: nil, limit: 100, offset: 0).sessions.first { $0.id == target.id }?.pinned
        }

        try await client.setPinned(!original, sessionID: target.id, profile: target.profile)
        do {
            #expect(try await pinned() == !original)
        } catch {
            try? await client.setPinned(original, sessionID: target.id, profile: target.profile)
            throw error
        }
        try await client.setPinned(original, sessionID: target.id, profile: target.profile)
        #expect(try await pinned() == original)
    }

    @Test func gatewayTicketIsMinted() async throws {
        let context = try await LiveSession.shared.value
        let url = try await context.client.gatewayConnectionURL()
        #expect(url.scheme == "ws")
        #expect(url.path == "/api/ws")
        let ticket = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ticket" }?.value
        #expect(ticket?.isEmpty == false)
        let second = try await context.client.gatewayConnectionURL()
        #expect(second != url)  // single-use tickets: every call mints a new one
    }

    @Test func missingMediaFailsCleanly() async throws {
        let context = try await LiveSession.shared.value
        await #expect {
            _ = try await context.client.media(path: "/definitely/not/here/hermes-ios-missing.png")
        } throws: { error in
            switch error as? DashboardError {
            case .notFound?, .http?: true
            default: false
            }
        }
        #expect(context.expiredCount.value == 0)
    }

    @Test func unauthenticatedRequestsAreRejected() async throws {
        let context = try await LiveSession.shared.value
        let expired = Counter()
        let bogus = Account(server: context.server, credential: .sessionToken("not-a-token"), displayName: nil)
        let client = DashboardClient(account: bogus, store: nil, onSessionExpired: { expired.increment() })
        await #expect(throws: AuthError.sessionExpired) { _ = try await client.me() }
        #expect(expired.value == 1)
    }

    @Test func expiredAccessTokenIsRefreshedTransparently() async throws {
        let context = try await LiveSession.shared.value
        // Refreshes with the shared session's own refresh token; the client under test starts from a revoked access token.
        guard case var .bearer(tokens) = context.account.credential else {
            Issue.record("expected bearer")
            return
        }
        tokens.accessToken = "revoked-access-token"
        let account = Account(server: context.server, credential: .bearer(tokens), displayName: context.account.displayName)
        let store = InMemoryAccountStore(account: account)  // the store must hold the credential being replaced to be updated
        let client = DashboardClient(account: account, store: store, onSessionExpired: {})

        let identity = try await client.me()
        #expect(identity.userID == context.configuration.username)

        guard case let .bearer(refreshed) = await client.account.credential else {
            Issue.record("expected bearer after refresh")
            return
        }
        #expect(refreshed.accessToken != "revoked-access-token")
        #expect(try store.load()?.credential == .bearer(refreshed))
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["HERMES_LIVE_NEGATIVE"] == "1",
        "set HERMES_LIVE_NEGATIVE=1 (counts against the login rate limit)"
    ))
    func wrongPasswordMapsToInvalidCredentials() async throws {
        let context = try await LiveSession.shared.value
        await #expect(throws: AuthError.invalidCredentials) {
            try await AuthService().signInWithPassword(
                server: context.server, provider: "basic", username: context.configuration.username,
                password: "definitely-not-the-password"
            )
        }
    }

    @Test func unknownProviderMapsToUnknownProvider() async throws {
        let context = try await LiveSession.shared.value
        await #expect {
            try await AuthService().signInWithPassword(server: context.server, provider: "no-such-provider", username: "u", password: "p")
        } throws: { error in
            // The broker answers 404 for an unknown provider at authorize time.
            (error as? AuthError) == .unknownProvider
        }
    }
}
