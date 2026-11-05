import Foundation
import HermesCore
import Observation

/// The "Connect to existing Hermes" screen: gateway URL → discovery → the sign-in methods the gateway offers.
@MainActor
@Observable
final class LoginViewModel {
    enum Stage: Equatable {
        /// Waiting for a (valid) gateway URL.
        case address
        /// Asking the gateway which sign-in methods it supports.
        case detecting
        case methods(AuthDiscovery)
    }

    /// Which control is busy, so only that button shows a spinner while the others disable.
    enum Activity: Equatable {
        case password
        case browser(provider: String)
        case token
        case connect
    }

    nonisolated enum Message {
        static let unreachable = "Hermes can't reach that address. Check the URL and that the other computer is running Hermes — "
            + "sign-in options appear once it answers."
        static let insecure = "Use https:// for remote gateways."
        static let enterURL = "Enter your gateway URL."
        static let invalidURL = "That doesn't look like a valid gateway URL."
        static let invalidCredentials = "Incorrect username or password."
        static let rateLimited = "Too many login attempts. Try again shortly."
        static let browserCancelled = "The sign-in window closed before authentication completed."
        static let providerUnavailable = "The sign-in provider is unavailable right now. Try again shortly."
        static let signInFailed = "Sign-in failed"
        static let sessionExpired = "Your session expired. Sign in again."
    }

    // MARK: Fields

    var urlText: String {
        didSet { if urlText != oldValue { urlTextDidChange() } }
    }
    var username = ""
    var password = ""
    var sessionToken = ""
    var showsTokenEntry = false

    // MARK: Observable state

    private(set) var stage: Stage = .address
    private(set) var activity: Activity?
    private(set) var errorMessage: String?

    // MARK: Dependencies

    @ObservationIgnored private let auth: any AuthServicing
    @ObservationIgnored private let presenter: any BrowserAuthPresenting
    @ObservationIgnored private let onSignedIn: (Account) async -> Void
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryGeneration = 0

    init(
        auth: any AuthServicing,
        presenter: any BrowserAuthPresenting,
        initialURL: String = "",
        notice: String? = nil,
        debounce: Duration = .milliseconds(600),
        sleep: @escaping Sleep = Sleeper.real,
        onSignedIn: @escaping (Account) async -> Void
    ) {
        self.auth = auth
        self.presenter = presenter
        self.onSignedIn = onSignedIn
        self.debounce = debounce
        self.sleep = sleep
        urlText = initialURL
        errorMessage = notice
    }

    // MARK: Derived

    var isDetecting: Bool { stage == .detecting }
    var isBusy: Bool { activity != nil }

    var discovery: AuthDiscovery? {
        if case let .methods(discovery) = stage { return discovery }
        return nil
    }

    var address: ServerAddress? { try? ServerAddress.parse(urlText) }

    /// Any non-empty text can be submitted: an unusable URL gets an explanation on tap instead of a dead button.
    var canContinue: Bool {
        !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isDetecting && !isBusy
    }

    var canSignInWithPassword: Bool {
        !isBusy && !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
    }

    var canSignInWithToken: Bool {
        !isBusy && !sessionToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The session-token disclosure opens by itself when it is the only way in.
    var tokenEntryIsOnlyMethod: Bool {
        guard let discovery else { return false }
        return discovery.requiresSignIn && discovery.passwordProviders.isEmpty && discovery.browserProviders.isEmpty
    }

    /// One "continue in the browser" button. Interactive (OIDC) providers always get one; a username/password provider
    /// also gets one because the gateway's own `/login` page can complete it (Desktop's "Sign in" does the same), which
    /// is the only route for accounts that need the web form (SSO redirect, 2FA behind a reverse proxy, password managers).
    struct BrowserOption: Identifiable, Equatable {
        var provider: AuthProviderInfo
        var title: String
        var id: String { provider.name }
    }

    var browserOptions: [BrowserOption] {
        guard let discovery, discovery.requiresSignIn else { return [] }
        var options = discovery.browserProviders.map {
            BrowserOption(provider: $0, title: "Sign in with \($0.displayName)")
        }
        if let password = discovery.passwordProviders.first {
            options.append(BrowserOption(provider: password, title: "Sign in with browser"))
        }
        return options
    }

    // MARK: Lifecycle

    /// Called when the screen appears: a pre-filled URL starts detection immediately.
    func start() {
        guard stage == .address, address != nil, discoveryTask == nil else { return }
        scheduleDiscovery(after: nil)
    }

    private func urlTextDidChange() {
        invalidateDiscovery()
        stage = .address
        if activity == nil { errorMessage = nil }
        guard let address, Self.looksComplete(address) else { return }
        scheduleDiscovery(after: debounce)
    }

    /// Typing "h" or "http://127.0.0.1:9" parses, but only hosts that can be real are worth probing on a timer.
    nonisolated private static func looksComplete(_ address: ServerAddress) -> Bool {
        guard let host = address.baseURL.host else { return false }
        return host.contains(".") || host.contains(":") || host == "localhost"
    }

    // MARK: Discovery

    /// Explicit "Continue": reports problems instead of staying quiet.
    func continueTapped() async {
        invalidateDiscovery()
        errorMessage = nil
        let address: ServerAddress
        do {
            address = try ServerAddress.parse(urlText)
        } catch {
            errorMessage = Self.message(for: error)
            return
        }
        await discover(address, generation: discoveryGeneration, reportFailure: true)
    }

    private func scheduleDiscovery(after delay: Duration?) {
        invalidateDiscovery()
        guard let address else { return }
        let generation = discoveryGeneration
        discoveryTask = Task { [weak self] in
            guard let self else { return }
            if let delay {
                do { try await sleep(delay) } catch { return }
            }
            await discover(address, generation: generation, reportFailure: false)
        }
    }

    private func invalidateDiscovery() {
        discoveryGeneration += 1
        discoveryTask?.cancel()
        discoveryTask = nil
    }

    private func discover(_ address: ServerAddress, generation: Int, reportFailure: Bool) async {
        stage = .detecting
        do {
            let discovery = try await auth.discover(address)
            guard generation == discoveryGeneration else { return }
            errorMessage = nil
            stage = .methods(discovery)
            if tokenEntryIsOnlyMethod { showsTokenEntry = true }
        } catch {
            guard generation == discoveryGeneration else { return }
            stage = .address
            if reportFailure { errorMessage = Self.discoveryMessage(for: error) }
        }
    }

    // MARK: Sign-in

    func signInWithPassword() async {
        guard let discovery, let provider = discovery.passwordProviders.first, canSignInWithPassword else { return }
        let username = username.trimmingCharacters(in: .whitespaces)
        let password = password
        await signIn(.password) { [auth] in
            try await auth.signInWithPassword(server: discovery.server, provider: provider.name, username: username, password: password)
        }
    }

    func signInWithBrowser(provider: AuthProviderInfo) async {
        guard let discovery, !isBusy else { return }
        await signIn(.browser(provider: provider.name)) { [auth, presenter] in
            try await auth.signInWithBrowser(server: discovery.server, provider: provider.name, presenter: presenter)
        }
    }

    func signInWithToken() async {
        guard let discovery, canSignInWithToken else { return }
        let token = sessionToken.trimmingCharacters(in: .whitespacesAndNewlines)
        await signIn(.token) { [auth] in
            try await auth.signInWithSessionToken(server: discovery.server, token: token)
        }
    }

    /// Loopback gateway with the auth gate off.
    func connect() async {
        guard let discovery, !isBusy else { return }
        await signIn(.connect) { [auth] in
            try await auth.connectWithoutSignIn(server: discovery.server)
        }
    }

    private func signIn(_ activity: Activity, _ operation: @Sendable () async throws -> Account) async {
        self.activity = activity
        errorMessage = nil
        defer { self.activity = nil }
        do {
            let account = try await operation()
            await onSignedIn(account)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    // MARK: Error copy

    /// Discovery only distinguishes "insecure remote" from "nothing answered".
    nonisolated static func discoveryMessage(for error: any Error) -> String {
        (error as? AuthError) == .insecureServer ? Message.insecure : Message.unreachable
    }

    nonisolated static func message(for error: any Error) -> String {
        if let error = error as? ServerAddressError {
            switch error {
            case .empty: return Message.enterURL
            case .invalid: return Message.invalidURL
            case .insecureRemote: return Message.insecure
            }
        }
        if let error = error as? AuthError {
            switch error {
            case .invalidCredentials: return Message.invalidCredentials
            case .rateLimited: return Message.rateLimited
            case .cancelled: return Message.browserCancelled
            case .insecureServer: return Message.insecure
            case .providerUnavailable: return Message.providerUnavailable
            case .sessionExpired: return Message.sessionExpired
            case .unknownProvider, .stateMismatch, .unexpected: return Message.signInFailed
            }
        }
        if error is DashboardError || error is URLError { return Message.unreachable }
        return Message.signInFailed
    }
}
