import Foundation
import HermesCore
import Synchronization

/// Scriptable `AuthServicing`. Calls are recorded as strings in `calls`; calls made through `behindProxy(_:)` carry the
/// cookie names, e.g. `password(basic,tester,pw)@[authelia_session]`.
final class FakeAuth: AuthServicing {
    struct State {
        var calls: [String] = []
        var discoverResult: Result<AuthDiscovery, any Error>
        /// What discovery answers once requests carry proxy cookies; `nil` = same as `discoverResult`.
        var proxiedDiscoverResult: Result<AuthDiscovery, any Error>?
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
    static let proxyCookie = ProxyCookie(name: "authelia_session", value: "S", domain: "127.0.0.1")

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

    /// A gateway only a sign-in proxy answers for.
    static func proxyDiscovery() -> AuthDiscovery {
        .behindProxy(server: server, loginURL: URL(string: "https://auth.example.com/?rd=http%3A%2F%2F127.0.0.1%3A9119"))
    }

    let state: Mutex<State>

    init(discovery: AuthDiscovery = FakeAuth.discovery()) {
        state = Mutex(State(discoverResult: .success(discovery)))
    }

    var calls: [String] { state.withLock { $0.calls } }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    fileprivate func record(
        _ call: String, via cookies: [ProxyCookie], _ result: (State) -> Result<Account, any Error>
    ) throws -> Account {
        try state.withLock { state in
            state.calls.append(call + Self.suffix(cookies))
            return try result(state).get()
        }
    }

    fileprivate static func suffix(_ cookies: [ProxyCookie]) -> String {
        cookies.isEmpty ? "" : "@[" + cookies.map(\.name).joined(separator: ",") + "]"
    }

    fileprivate func discover(_ server: ServerAddress, via cookies: [ProxyCookie]) throws -> AuthDiscovery {
        try state.withLock { state in
            state.calls.append("discover(\(server))" + Self.suffix(cookies))
            if !cookies.isEmpty, let proxied = state.proxiedDiscoverResult { return try proxied.get() }
            return try state.discoverResult.get()
        }
    }

    func discover(_ server: ServerAddress) async throws -> AuthDiscovery {
        try discover(server, via: [])
    }

    func signInThroughProxy(server: ServerAddress, presenter: any ProxyAuthPresenting) async throws -> [ProxyCookie] {
        state.withLock { $0.calls.append("proxy(\(server))") }
        return try await presenter.signIn(at: server.baseURL) { _ in true }
    }

    func behindProxy(_ cookies: [ProxyCookie]) -> any AuthServicing {
        cookies.isEmpty ? self : ProxiedFakeAuth(base: self, cookies: cookies)
    }

    func signInWithPassword(server: ServerAddress, provider: String, username: String, password: String) async throws -> Account {
        try record("password(\(provider),\(username),\(password))", via: []) { $0.passwordResult }
    }

    func signInWithBrowser(server: ServerAddress, provider: String?, presenter: any BrowserAuthPresenting) async throws -> Account {
        try await presenter.authenticate(at: server.baseURL) { () }
        return try record("browser(\(provider ?? "nil"))", via: []) { $0.browserResult }
    }

    func signInWithSessionToken(server: ServerAddress, token: String) async throws -> Account {
        try record("token(\(token))", via: []) { $0.tokenResult }
    }

    func connectWithoutSignIn(server: ServerAddress) async throws -> Account {
        try record("connect", via: []) { $0.connectResult }
    }
}

/// `FakeAuth` as returned by `behindProxy(_:)`: the same script and call log, with the cookies noted on every call.
struct ProxiedFakeAuth: AuthServicing {
    let base: FakeAuth
    let cookies: [ProxyCookie]

    func discover(_ server: ServerAddress) async throws -> AuthDiscovery {
        try base.discover(server, via: cookies)
    }

    func signInThroughProxy(server: ServerAddress, presenter: any ProxyAuthPresenting) async throws -> [ProxyCookie] {
        try await base.signInThroughProxy(server: server, presenter: presenter)
    }

    func behindProxy(_ cookies: [ProxyCookie]) -> any AuthServicing {
        Self(base: base, cookies: cookies)
    }

    func signInWithPassword(server: ServerAddress, provider: String, username: String, password: String) async throws -> Account {
        try base.record("password(\(provider),\(username),\(password))", via: cookies) { $0.passwordResult }
    }

    func signInWithBrowser(server: ServerAddress, provider: String?, presenter: any BrowserAuthPresenting) async throws -> Account {
        try await presenter.authenticate(at: server.baseURL) { () }
        return try base.record("browser(\(provider ?? "nil"))", via: cookies) { $0.browserResult }
    }

    func signInWithSessionToken(server: ServerAddress, token: String) async throws -> Account {
        try base.record("token(\(token))", via: cookies) { $0.tokenResult }
    }

    func connectWithoutSignIn(server: ServerAddress) async throws -> Account {
        try base.record("connect", via: cookies) { $0.connectResult }
    }
}

/// Stands in for the system browser sheet (ASWebAuthenticationSession).
final class FakePresenter: BrowserAuthPresenting {
    private let shown = Mutex<[URL]>([])

    /// URLs this presenter was asked to show.
    var urls: [URL] { shown.withLock { $0 } }

    // `@concurrent` spells out what HermesCore (compiled without NonisolatedNonsendingByDefault) declares.
    func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable @concurrent () async throws -> T) async throws -> T {
        shown.withLock { $0.append(url) }
        return try await until()
    }
}

/// Stands in for the proxy sign-in sheet: "the user signs in" by returning `result`. Also the browser sign-in sheet
/// that shares the proxy's web view.
final class FakeProxyPresenter: ProxyAuthPresenting {
    private struct State {
        var result: Result<[ProxyCookie], any Error>
        var urls: [URL] = []
        var browserURLs: [URL] = []
    }

    private let state: Mutex<State>

    init(result: Result<[ProxyCookie], any Error> = .success([FakeAuth.proxyCookie])) {
        state = Mutex(State(result: result))
    }

    /// URLs shown for the proxy sign-in.
    var urls: [URL] { state.withLock { $0.urls } }
    /// URLs shown for Hermes' browser sign-in.
    var browserURLs: [URL] { state.withLock { $0.browserURLs } }

    func signIn(
        at url: URL, accepts: @escaping @Sendable @concurrent ([ProxyCookie]) async -> Bool
    ) async throws -> [ProxyCookie] {
        try state.withLock { state in
            state.urls.append(url)
            return try state.result.get()
        }
    }

    func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable @concurrent () async throws -> T) async throws -> T {
        state.withLock { $0.browserURLs.append(url) }
        return try await until()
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
