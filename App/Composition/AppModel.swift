import Foundation
import HermesCore
import HermesNetworking
import HermesWatchKit
import Observation

/// Root of the app: decides between Login and the main UI, and moves between them.
@MainActor
@Observable
final class AppModel {
    enum Phase {
        /// Reading the Keychain.
        case launching
        case signedOut(LoginViewModel)
        case signedIn(AppSession)

        /// Identity of the screen, so SwiftUI animates only real transitions.
        var screenID: String {
            switch self {
            case .launching: "launching"
            case let .signedOut(model): "signedOut-\(ObjectIdentifier(model).hashValue)"
            case let .signedIn(session): "signedIn-\(ObjectIdentifier(session).hashValue)"
            }
        }
    }

    /// Callbacks and services a session needs from its owner.
    struct SessionHooks {
        /// The dashboard client could no longer authenticate (refresh failed). May be called from any thread.
        var onSessionExpired: @Sendable () -> Void
        /// The sign-in proxy stopped accepting the account's cookies (`true`) or the gateway answers again (`false`). The
        /// account stays signed in. May be called from any thread.
        var onProxySessionChange: @Sendable (_ lapsed: Bool) -> Void
        var signOut: @MainActor () async -> Void
        /// The store for this session's `DashboardClient`; revoked before sign-out clears the real one.
        var store: any AccountStoring
    }

    typealias SessionFactory = @MainActor (Account, SessionHooks) -> AppSession

    private(set) var phase: Phase = .launching

    @ObservationIgnored private let auth: any AuthServicing
    @ObservationIgnored private let store: any AccountStoring
    @ObservationIgnored private let presenter: any BrowserAuthPresenting
    @ObservationIgnored private let proxyPresenter: any ProxyAuthPresenting
    @ObservationIgnored private let options: LaunchOptions
    @ObservationIgnored private let makeSession: SessionFactory
    /// Tells whoever needs to know that nobody is signed in (the Share extension's snapshot).
    @ObservationIgnored private let onSignedOut: @MainActor () -> Void
    @ObservationIgnored private let loginDebounce: Duration
    @ObservationIgnored private var sessionGeneration = 0
    @ObservationIgnored private var scopedStore: SessionScopedAccountStore?
    /// Hands the account to the paired Apple Watch.
    @ObservationIgnored private let watchSender = WatchHandoffSender()
    @ObservationIgnored private var watchResend: Task<Void, Never>?
    /// Teardown of the previous session (stop gateway, then clear the Keychain). A new sign-in waits for it.
    @ObservationIgnored private var teardown: Task<Void, Never>?

    init(
        auth: any AuthServicing,
        store: any AccountStoring,
        presenter: any BrowserAuthPresenting,
        proxyPresenter: any ProxyAuthPresenting,
        options: LaunchOptions = .current,
        loginDebounce: Duration = .milliseconds(600),
        onSignedOut: @escaping @MainActor () -> Void = {},
        makeSession: @escaping SessionFactory
    ) {
        self.auth = auth
        self.store = store
        self.presenter = presenter
        self.proxyPresenter = proxyPresenter
        self.options = options
        self.loginDebounce = loginDebounce
        self.onSignedOut = onSignedOut
        self.makeSession = makeSession
        watchSender.renewTokens = { [weak self] stale in await self?.tokensForWatch(replacing: stale) }
    }

    /// The Watch's access token ran out: this process holds the sign-in's refresh token alone and answers with a fresh access
    /// token (never the refresh token). A request that woke the app waits a moment for the sign-in to be read.
    private func tokensForWatch(replacing stale: String) async -> TokenSet? {
        for _ in 0..<40 {
            if case .launching = phase { try? await Task.sleep(for: .milliseconds(250)) } else { break }
        }
        guard case let .signedIn(session) = phase, let client = session.dashboard as? DashboardClient else { return nil }
        guard var tokens = try? await client.tokens(replacing: stale) else { return nil }
        tokens.refreshToken = nil
        return tokens
    }

    // MARK: Launch

    /// Loads the stored account and shows the main UI right away; the account is validated in the background.
    /// Returns once validation finished.
    func launch() async {
        guard case .launching = phase else { return }
        if options.resetState { Self.wipeLocalState(store) }
        let stored: Account?
        do {
            stored = try store.load()
        } catch {
            // Not "signed out": the Keychain could not be read (a locked device, for one). Nothing is cleared.
            AppLog.auth.error("reading the saved account failed: \(String(describing: error), privacy: .private)")
            phase = .signedOut(makeLoginModel(initialURL: "", notice: LoginViewModel.Message.keychainUnreadable))
            return
        }
        guard let account = stored else {
            watchSender.send(account: nil, newChatProfile: nil)
            #if DEBUG
            if let token = options.sessionToken, let server = options.prefilledServer,
               let address = try? ServerAddress.parse(server) {
                do {
                    await completeSignIn(try await auth.signInWithSessionToken(server: address, token: token))
                    return
                } catch {
                    AppLog.auth.error("the UI test token sign-in failed: \(String(describing: error), privacy: .private)")
                }
            }
            #endif
            onSignedOut()
            phase = .signedOut(makeLoginModel(initialURL: options.prefilledServer ?? "", notice: nil))
            return
        }
        let session = enter(account)
        await validate(session)
    }

    private func validate(_ session: AppSession) async {
        do {
            _ = try await session.dashboard.me()
        } catch {
            // Only an unrecoverable 401 ends the session; being offline must not sign anyone out.
            if (error as? AuthError) == .sessionExpired { await expire(session) }
        }
    }

    // MARK: Transitions

    private func makeLoginModel(initialURL: String, notice: String?) -> LoginViewModel {
        LoginViewModel(
            auth: auth,
            presenter: presenter,
            proxyPresenter: proxyPresenter,
            initialURL: initialURL,
            notice: notice,
            debounce: loginDebounce
        ) { [weak self] account in
            await self?.completeSignIn(account)
        }
    }

    private func completeSignIn(_ account: Account) async {
        // Never race the previous session's Keychain clear.
        await teardown?.value
        // A Keychain failure must not block the user from working; they just sign in again next launch.
        do {
            try store.save(account)
        } catch {
            AppLog.auth.error("saving the account failed: \(String(describing: error), privacy: .private)")
        }
        enter(account)
    }

    @discardableResult
    private func enter(_ account: Account) -> AppSession {
        sessionGeneration += 1
        let generation = sessionGeneration
        let scoped = SessionScopedAccountStore(base: store) { [weak self] saved in
            Task { @MainActor in self?.accountRefreshed(saved, generation: generation) }
        }
        scopedStore = scoped
        let hooks = SessionHooks(
            onSessionExpired: { [weak self] in
                Task { @MainActor in await self?.expire(generation: generation) }
            },
            onProxySessionChange: { [weak self] lapsed in
                Task { @MainActor in self?.proxyChanged(lapsed: lapsed, generation: generation) }
            },
            signOut: { [weak self] in
                await self?.signOut(generation: generation)
            },
            store: scoped
        )
        let session = makeSession(account, hooks)
        session.proxySignIn = { [weak self] in await self?.renewProxySession(generation: generation) }
        phase = .signedIn(session)
        session.begin()
        watchResend?.cancel()
        watchSender.send(account: account, newChatProfile: nil)
        return session
    }

    /// A token refresh saved a new account: the Watch gets it too (debounced; refreshes can come in bursts).
    private func accountRefreshed(_ account: Account, generation: Int) {
        guard generation == sessionGeneration else { return }
        watchResend?.cancel()
        watchResend = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, generation == sessionGeneration else { return }
            watchSender.send(account: account, newChatProfile: nil)
        }
    }

    /// The proxy took over or gave the gateway back: the session shows the prompt; nobody is signed out.
    private func proxyChanged(lapsed: Bool, generation: Int) {
        guard generation == sessionGeneration, case let .signedIn(session) = phase else { return }
        session.proxyChanged(lapsed: lapsed)
    }

    /// Signs in to the proxy again and hands its cookies to the session's client. Only a cancelled or failed sheet leaves
    /// things as they were; the account is never cleared here.
    private func renewProxySession(generation: Int) async {
        guard generation == sessionGeneration, case let .signedIn(session) = phase,
              let renewer = session.dashboard as? any ProxySessionRenewing else { return }
        do {
            let cookies = try await auth.signInThroughProxy(server: session.account.server, presenter: proxyPresenter)
            guard generation == sessionGeneration else { return }
            await renewer.renewProxyCookies(cookies)
            session.proxyRenewed()
        } catch {
            if (error as? AuthError) != .cancelled {
                AppLog.auth.error("proxy re-sign-in failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// Signs out of the current session: stops the gateway, clears the Keychain, back to Login.
    func signOut() async {
        await signOut(generation: sessionGeneration)
    }

    private func signOut(generation: Int) async {
        guard generation == sessionGeneration, case let .signedIn(session) = phase else { return }
        await leave(session, notice: nil)
    }

    private func expire(_ session: AppSession) async {
        guard case let .signedIn(current) = phase, current === session else { return }
        await expire(generation: sessionGeneration)
    }

    private func expire(generation: Int) async {
        guard generation == sessionGeneration, case let .signedIn(session) = phase else { return }
        await leave(session, notice: LoginViewModel.Message.sessionExpired)
    }

    /// Order matters: revoke the session's store (no more Keychain writes from its client), stop the session, and only
    /// then clear the Keychain. The screen flips first so the transition starts immediately.
    private func leave(_ session: AppSession, notice: String?) async {
        sessionGeneration += 1
        scopedStore?.revoke()
        scopedStore = nil
        watchResend?.cancel()
        watchSender.send(account: nil, newChatProfile: nil)
        phase = .signedOut(makeLoginModel(initialURL: session.account.server.description, notice: notice))
        let task = Task { [store, onSignedOut] in
            await session.end()
            onSignedOut()
            Self.clear(store)
        }
        teardown = task
        await task.value
    }

    /// A failed clear leaves the account in the Keychain (the next launch would sign in again): logged, never silent.
    nonisolated private static func clear(_ store: any AccountStoring) {
        do {
            try store.clear()
        } catch {
            AppLog.auth.error("clearing the saved account failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// `-HermesResetState`: the stored account and every local preference go (UI tests start from a clean slate).
    private static func wipeLocalState(_ store: any AccountStoring) {
        clear(store)
        if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }
}
