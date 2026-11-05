import Foundation
import HermesCore
import Synchronization

/// Scriptable `AuthServicing`. Calls are recorded as strings in `calls`.
final class FakeAuth: AuthServicing {
    struct State {
        var calls: [String] = []
        var discoverResult: Result<AuthDiscovery, any Error>
        var passwordResult: Result<Account, any Error> = .success(FakeAuth.account)
        var browserResult: Result<Account, any Error> = .success(FakeAuth.account)
        var tokenResult: Result<Account, any Error> = .success(FakeAuth.account)
        var connectResult: Result<Account, any Error> = .success(FakeAuth.account)
    }

    static let server = ServerAddress(baseURL: URL(string: "http://127.0.0.1:9119")!)
    static let account = Account(
        server: server,
        credential: .bearer(TokenSet(accessToken: "access", refreshToken: "refresh", expiresAt: nil, provider: "basic", userID: "tester")),
        displayName: "Tester"
    )

    static func discovery(authRequired: Bool = true, providers: [AuthProviderInfo]? = nil) -> AuthDiscovery {
        let providers = providers ?? [AuthProviderInfo(name: "basic", displayName: "Username & Password", supportsPassword: true)]
        return AuthDiscovery(
            server: server,
            status: ServerStatus(
                version: "0.22.7", authRequired: authRequired, authProviders: providers.map(\.name), authFlows: [], gatewayRunning: true
            ),
            providers: providers
        )
    }

    let state: Mutex<State>

    init(discovery: AuthDiscovery = FakeAuth.discovery()) {
        state = Mutex(State(discoverResult: .success(discovery)))
    }

    var calls: [String] { state.withLock { $0.calls } }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    private func record(_ call: String, _ result: (State) -> Result<Account, any Error>) throws -> Account {
        try state.withLock { state in
            state.calls.append(call)
            return try result(state).get()
        }
    }

    func discover(_ server: ServerAddress) async throws -> AuthDiscovery {
        try state.withLock { state in
            state.calls.append("discover(\(server))")
            return try state.discoverResult.get()
        }
    }

    func signInWithPassword(server: ServerAddress, provider: String, username: String, password: String) async throws -> Account {
        try record("password(\(provider),\(username),\(password))") { $0.passwordResult }
    }

    func signInWithBrowser(server: ServerAddress, provider: String?, presenter: any BrowserAuthPresenting) async throws -> Account {
        try record("browser(\(provider ?? "nil"))") { $0.browserResult }
    }

    func signInWithSessionToken(server: ServerAddress, token: String) async throws -> Account {
        try record("token(\(token))") { $0.tokenResult }
    }

    func connectWithoutSignIn(server: ServerAddress) async throws -> Account {
        try record("connect") { $0.connectResult }
    }
}

struct FakePresenter: BrowserAuthPresenting {
    // `@concurrent` spells out what HermesCore (compiled without NonisolatedNonsendingByDefault) declares.
    func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable @concurrent () async throws -> T) async throws -> T {
        try await until()
    }
}

/// In-memory `AccountStoring` that records saves and clears.
final class FakeAccountStore: AccountStoring {
    struct State {
        var account: Account?
        var saveCount = 0
        var clearCount = 0
        var loadError: (any Error)?
        /// "save" / "clear" in call order.
        var events: [String] = []
        /// Called (outside the lock) at the end of every `clear()`.
        var onClear: (@Sendable () -> Void)?
    }

    let state: Mutex<State>

    init(account: Account? = nil) {
        state = Mutex(State(account: account))
    }

    var account: Account? { state.withLock { $0.account } }
    var clearCount: Int { state.withLock { $0.clearCount } }
    var saveCount: Int { state.withLock { $0.saveCount } }
    var events: [String] { state.withLock { $0.events } }

    func load() throws -> Account? {
        try state.withLock { state in
            if let error = state.loadError { throw error }
            return state.account
        }
    }

    func save(_ account: Account) throws {
        state.withLock { state in
            state.account = account
            state.saveCount += 1
            state.events.append("save")
        }
    }

    func clear() throws {
        let hook = state.withLock { state in
            state.account = nil
            state.clearCount += 1
            state.events.append("clear")
            return state.onClear
        }
        // Runs outside the lock so the hook may inspect other fakes.
        hook?()
    }
}
