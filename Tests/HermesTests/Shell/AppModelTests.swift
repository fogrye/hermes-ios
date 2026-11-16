import Foundation
import HermesCore
import Synchronization
import Testing
@testable import Hermes

@MainActor
struct AppModelTests {
    /// Records the hooks each created session received (newest last). `Mutex` is noncopyable, hence the class.
    final class HookLog: Sendable {
        private let storage = Mutex<[AppModel.SessionHooks]>([])
        func withLock<R>(_ body: (inout [AppModel.SessionHooks]) -> R) -> R { storage.withLock { body(&$0) } }
    }

    /// Everything an `AppModel` test needs, with the session factory wired to fakes.
    @MainActor final class Harness {
        let auth: FakeAuth
        let store: FakeAccountStore
        let dashboard = FakeDashboard()
        let gateway = FakeGateway()
        let model: AppModel
        let hooks = HookLog()

        init(
            storedAccount: Account? = nil,
            options: LaunchOptions = LaunchOptions(),
            auth: FakeAuth = FakeAuth(),
            proxyPresenter: FakeProxyPresenter = FakeProxyPresenter(),
            sleeper: ManualSleeper? = nil
        ) {
            self.auth = auth
            store = FakeAccountStore(account: storedAccount)
            let dashboard = dashboard
            let gateway = gateway
            let hooks = hooks
            let defaults = TestDefaults.make()
            let preferences = Preferences(defaults: defaults)
            model = AppModel(
                auth: auth, store: store, presenter: FakePresenter(), proxyPresenter: proxyPresenter,
                options: options, loginDebounce: .zero
            ) { account, sessionHooks in
                hooks.withLock { $0.append(sessionHooks) }
                return AppSession(
                    account: account, dashboard: dashboard, gateway: gateway, cron: FakeCron(), memory: FakeMemory(),
                    projects: FakeProjects(), preferences: preferences,
                    media: MediaFactory(
                        makeRecorder: { FakeVoiceRecorder() },
                        makeTranscriber: { _, _, _ in FakeTranscriber(result: .success("")) }
                    ),
                    defaults: defaults,
                    sleep: sleeper?.sleep ?? noSleep,
                    signOut: sessionHooks.signOut
                )
            }
        }

        var session: AppSession? {
            if case let .signedIn(session) = model.phase { return session }
            return nil
        }

        var login: LoginViewModel? {
            if case let .signedOut(login) = model.phase { return login }
            return nil
        }
    }

    // MARK: Launch

    @Test func startsInLaunchingUntilLaunchRuns() {
        let h = Harness()
        guard case .launching = h.model.phase else {
            Issue.record("expected .launching")
            return
        }
    }

    @Test func noStoredAccountShowsLogin() async {
        let h = Harness()
        await h.model.launch()
        #expect(h.login != nil)
        #expect(h.login?.errorMessage == nil)
        #expect(h.session == nil)
        #expect(h.dashboard.calls.isEmpty, "no network without an account")
    }

    @Test func theUITestServerPrefillsTheLoginURL() async {
        let h = Harness(options: LaunchOptions(prefilledServer: "http://127.0.0.1:9119"))
        await h.model.launch()
        #expect(h.login?.urlText == "http://127.0.0.1:9119")
    }

    @Test func theUITestTokenSignsInAtLaunchWithoutTheLoginScreen() async {
        let h = Harness(options: LaunchOptions(prefilledServer: "http://127.0.0.1:9119", sessionToken: "audit-token"))
        await h.model.launch()
        #expect(h.auth.calls == ["token(audit-token)"])
        #expect(h.session?.account == FakeAuth.account)
        #expect(h.store.account == FakeAuth.account)
        #expect(h.login == nil)
    }

    @Test func aRefusedUITestTokenFallsBackToTheLoginScreen() async {
        let auth = FakeAuth()
        auth.update { $0.tokenResult = .failure(AuthError.sessionExpired) }
        let h = Harness(options: LaunchOptions(prefilledServer: "http://127.0.0.1:9119", sessionToken: "bad"), auth: auth)
        await h.model.launch()
        #expect(h.session == nil)
        #expect(h.login?.urlText == "http://127.0.0.1:9119")
    }

    @Test func resetStateClearsTheStoredAccountBeforeLoading() async {
        let h = Harness(storedAccount: FakeAuth.account, options: LaunchOptions(resetState: true))
        await h.model.launch()
        #expect(h.store.account == nil)
        #expect(h.login != nil)
        #expect(h.session == nil)
    }

    @Test func storedAccountShowsTheMainUIAndIsValidatedWithMe() async {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()

        #expect(h.session?.account == FakeAuth.account)
        #expect(h.dashboard.calls.contains("me"))
        await h.session?.startTask?.value
        #expect(h.gateway.lifecycleCalls == ["start"])
        #expect(h.store.clearCount == 0)
    }

    @Test func anExpiredStoredAccountReturnsToLoginWithTheNoticeAndURL() async {
        let h = Harness(storedAccount: FakeAuth.account)
        h.dashboard.update { $0.meResult = .failure(AuthError.sessionExpired) }
        await h.model.launch()

        #expect(h.session == nil)
        #expect(h.login?.errorMessage == "Your session expired. Sign in again.")
        #expect(h.login?.urlText == "http://127.0.0.1:9119")
        #expect(h.store.account == nil)
        #expect(h.gateway.lifecycleCalls.last == "stop", "the gateway of the dead session is shut down")
    }

    /// A proxy session that ran out looks like any other expiry to the dashboard client; the login screen then offers
    /// the proxy sign-in again with the URL prefilled.
    @Test func anExpiredProxySessionOffersTheProxySignInAgain() async {
        let proxied = Account(
            server: FakeAuth.server, credential: .sessionToken("t"), displayName: "Tester", proxyCookies: [FakeAuth.proxyCookie]
        )
        let auth = FakeAuth()
        auth.update { $0.discoverResult = .success(FakeAuth.proxyDiscovery()) }
        let h = Harness(storedAccount: proxied, auth: auth)
        h.dashboard.update { $0.meResult = .failure(AuthError.sessionExpired) }
        await h.model.launch()

        let login = h.login
        #expect(login?.urlText == "http://127.0.0.1:9119")
        #expect(login?.errorMessage == "Your session expired. Sign in again.")
        #expect(h.store.account == nil, "the dead proxy cookies are not kept")
        login?.start()
        #expect(await eventually { login?.proxyDiscovery != nil })
        #expect(login?.errorMessage == "Your session expired. Sign in again.", "the notice stays above the proxy card")
        #expect(auth.calls == ["discover(http://127.0.0.1:9119)"], "discovery runs without the dead cookies")
    }

    @Test func beingOfflineAtLaunchDoesNotSignAnyoneOut() async {
        let h = Harness(storedAccount: FakeAuth.account)
        h.dashboard.update { $0.meResult = .failure(DashboardError.unreachable("offline")) }
        await h.model.launch()

        #expect(h.session != nil)
        #expect(h.store.account == FakeAuth.account)
        #expect(h.store.clearCount == 0)
    }

    @Test func aKeychainReadFailureFallsBackToLogin() async {
        let h = Harness(storedAccount: FakeAuth.account)
        h.store.state.withLock { $0.loadError = CocoaError(.fileReadNoPermission) }
        await h.model.launch()
        #expect(h.login != nil)
    }

    @Test func launchRunsOnlyOnce() async {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let first = h.session
        await h.model.launch()
        #expect(h.session === first)
        #expect(h.dashboard.calls.contains("me"))
    }

    // MARK: Sign-in

    @Test func signingInSavesTheAccountAndEntersTheMainUI() async throws {
        let h = Harness()
        await h.model.launch()
        let login = try #require(h.login)
        login.urlText = "127.0.0.1:9119"
        await login.continueTapped()
        login.username = "tester"
        login.password = "pw"
        await login.signInWithPassword()

        #expect(h.store.account == FakeAuth.account)
        let session = try #require(h.session)
        #expect(session.account == FakeAuth.account)
        await session.startTask?.value
        #expect(h.gateway.lifecycleCalls == ["start"])
    }

    @Test func sessionScreensChangeIdentityOnEveryTransition() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        let launching = h.model.phase.screenID
        await h.model.launch()
        let signedIn = h.model.phase.screenID
        await h.model.signOut()
        let signedOut = h.model.phase.screenID
        #expect(Set([launching, signedIn, signedOut]).count == 3)
    }

    // MARK: Sign-out and expiry

    @Test func signOutClearsTheKeychainStopsTheGatewayAndShowsLogin() async {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        await h.session?.startTask?.value

        await h.session?.settings.confirmSignOut()
        #expect(h.session == nil)
        #expect(h.store.account == nil)
        #expect(h.gateway.lifecycleCalls == ["start", "stop"])
        #expect(h.login?.errorMessage == nil, "a deliberate sign-out shows no notice")
        #expect(h.login?.urlText == "http://127.0.0.1:9119")
    }

    @Test func signOutWithoutASessionDoesNothing() async {
        let h = Harness()
        await h.model.launch()
        await h.model.signOut()
        #expect(h.login != nil)
        #expect(h.store.clearCount == 0)
    }

    @Test func theDashboardClientExpiringTheSessionSignsOutWithTheNotice() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let hook = try #require(h.hooks.withLock { $0.last })

        hook.onSessionExpired()
        #expect(await eventually { h.session == nil })
        #expect(h.login?.errorMessage == "Your session expired. Sign in again.")
        #expect(await eventually { h.store.account == nil }, "cleared once the session has been torn down")
    }

    @Test func aLateExpiryFromAnOldSessionCannotSignOutTheNewOne() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let oldHooks = try #require(h.hooks.withLock { $0.last })

        await h.model.signOut()
        let login = try #require(h.login)
        login.urlText = "127.0.0.1:9119"
        await login.continueTapped()
        login.username = "tester"
        login.password = "pw"
        await login.signInWithPassword()
        let newSession = try #require(h.session)

        oldHooks.onSessionExpired()
        await oldHooks.signOut()
        await drainMainActor()   // the stale expiry task has run its (synchronous) generation check
        #expect(h.session === newSession, "stale hooks are ignored")
    }

    @Test func expiryIsIdempotent() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let hook = try #require(h.hooks.withLock { $0.last })
        hook.onSessionExpired()
        hook.onSessionExpired()
        #expect(await eventually { h.session == nil })
        #expect(await eventually { h.store.account == nil }, "teardown finished")
        await drainMainActor()
        #expect(h.gateway.calls.filter { $0 == "stop" }.count == 1)
    }

    // MARK: Sign-in proxy lapse

    /// A proxy that stops accepting the cookies is not the end of the account: the session stays, the user is asked to sign in
    /// to the proxy again.
    @Test func aProxyLapseKeepsTheAccountAndAsksForTheProxySignIn() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let session = try #require(h.session)
        let hook = try #require(h.hooks.withLock { $0.last })

        hook.onProxySessionChange(true)
        #expect(await eventually { session.proxyLapsed && session.showsProxyPrompt })
        #expect(h.session === session, "still signed in")
        #expect(h.store.clearCount == 0)
        #expect(h.store.account != nil)
    }

    @Test func theGatewayAnsweringAgainClearsTheLapse() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let session = try #require(h.session)
        let hook = try #require(h.hooks.withLock { $0.last })
        hook.onProxySessionChange(true)
        #expect(await eventually { session.proxyLapsed })

        hook.onProxySessionChange(false)
        #expect(await eventually { !session.proxyLapsed && !session.showsProxyPrompt })
    }

    @Test func signingInToTheProxyAgainHandsTheNewCookiesToTheClientAndReconnects() async throws {
        let fresh = ProxyCookie(name: "authelia_session", value: "FRESH", domain: "127.0.0.1")
        let presenter = FakeProxyPresenter(result: .success([fresh]))
        let h = Harness(storedAccount: FakeAuth.account, proxyPresenter: presenter)
        await h.model.launch()
        await h.session?.startTask?.value
        let session = try #require(h.session)
        let hook = try #require(h.hooks.withLock { $0.last })
        hook.onProxySessionChange(true)
        #expect(await eventually { session.proxyLapsed })

        await session.signInToProxy()

        #expect(presenter.urls == [FakeAuth.server.baseURL])
        #expect(h.dashboard.state.withLock { $0.proxyRenewals } == [[fresh]])
        #expect(!session.proxyLapsed)
        #expect(await eventually { h.gateway.calls.contains("reconnectNow") })
        #expect(h.session === session)
        #expect(h.store.clearCount == 0)
    }

    @Test func cancellingTheProxySignInChangesNothingAndStillKeepsTheAccount() async throws {
        let presenter = FakeProxyPresenter(result: .failure(AuthError.cancelled))
        let h = Harness(storedAccount: FakeAuth.account, proxyPresenter: presenter)
        await h.model.launch()
        let session = try #require(h.session)
        let hook = try #require(h.hooks.withLock { $0.last })
        hook.onProxySessionChange(true)
        #expect(await eventually { session.proxyLapsed })

        await session.signInToProxy()

        #expect(session.proxyLapsed, "still lapsed: the user can try again from Settings")
        #expect(h.dashboard.state.withLock { $0.proxyRenewals }.isEmpty)
        #expect(h.session === session)
        #expect(h.store.clearCount == 0)
    }

    @Test func aLateProxyLapseFromAnOldSessionIsIgnored() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let oldHooks = try #require(h.hooks.withLock { $0.last })
        oldHooks.onSessionExpired()
        #expect(await eventually { h.session == nil })
        let login = try #require(h.login)
        login.urlText = "127.0.0.1:9119"
        await login.continueTapped()
        login.username = "tester"
        login.password = "pw"
        await login.signInWithPassword()
        let newSession = try #require(h.session)

        oldHooks.onProxySessionChange(true)
        await drainMainActor()
        #expect(!newSession.proxyLapsed)
    }

    // MARK: Refused socket

    private func startCount(_ gateway: FakeGateway) -> Int { gateway.calls.filter { $0 == "start" }.count }

    /// The gateway stopped for good because the proxy turned the device down: nothing restarts it until the proxy sign-in
    /// is renewed, and then it opens again.
    @Test func aRefusedSocketOpensAgainOnceTheProxyIsSignedInAgain() async throws {
        let sleeper = ManualSleeper()
        let h = Harness(storedAccount: FakeAuth.account, sleeper: sleeper)
        await h.model.launch()
        await h.session?.startTask?.value
        let session = try #require(h.session)
        let meBefore = h.dashboard.calls.filter { $0 == "me" }.count
        let sleepsBefore = sleeper.requestedDurations.count
        h.dashboard.update { $0.meResult = .failure(AuthError.proxySessionExpired) }

        h.gateway.setConnectionState(.failed(reason: "refused"))
        #expect(await eventually { session.status.state == .failed(reason: "refused") })
        #expect(await eventually { h.dashboard.calls.filter { $0 == "me" }.count > meBefore })
        for _ in 0..<10 { await drainMainActor() }
        #expect(sleeper.requestedDurations.count == sleepsBefore, "a lapsed proxy requests no backoff")
        #expect(startCount(h.gateway) == 1, "a lapsed proxy is not retried by itself")

        session.proxyRenewed()
        #expect(await eventually { startCount(h.gateway) == 2 })
    }

    @Test func anAcceptedAccountsRefusalsBackOffAndAConnectionResetsIt() async throws {
        let sleeper = ManualSleeper()
        let h = Harness(storedAccount: FakeAuth.account, sleeper: sleeper)
        await h.model.launch()
        await h.session?.startTask?.value
        let base = sleeper.requestedDurations.count
        let delays = { Array(sleeper.requestedDurations.dropFirst(base)) }

        for (round, expected) in [1, 2, 4].enumerated() {
            h.gateway.setConnectionState(.failed(reason: "refused"))
            #expect(await eventually { delays().count == round + 1 })
            #expect(delays().last == .seconds(expected))
            #expect(await eventually { sleeper.pendingCount == 1 })
            sleeper.releaseAll()
            #expect(await eventually { startCount(h.gateway) == round + 2 })
        }

        h.gateway.setConnectionState(.connected)
        await drainMainActor()
        h.gateway.setConnectionState(.failed(reason: "refused"))
        #expect(await eventually { delays().count == 4 })
        #expect(delays().last == .seconds(1), "a connection starts the backoff over")
    }

    @Test func aRefusedSocketOfAnAcceptedAccountOpensAgainByItself() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        await h.session?.startTask?.value
        let session = try #require(h.session)

        h.gateway.setConnectionState(.failed(reason: "refused"))
        #expect(await eventually { startCount(h.gateway) == 2 })
        #expect(h.session === session, "still signed in")
    }

    @Test func aRefusedSocketOfAnExpiredAccountSignsOutInsteadOfRestarting() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        await h.session?.startTask?.value
        let hook = try #require(h.hooks.withLock { $0.last })
        h.dashboard.update {
            $0.meResult = .failure(AuthError.sessionExpired)
            $0.onSessionExpired = hook.onSessionExpired
        }

        h.gateway.setConnectionState(.failed(reason: "refused"))
        #expect(await eventually { h.session == nil && h.store.clearCount == 1 })
        #expect(h.login != nil)
        #expect(h.gateway.lifecycleCalls == ["start", "stop"], "no restart before the sign-out")
    }

    @Test func theReconnectActionChecksTheAccountAndOpensTheSocketAtOnce() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        await h.session?.startTask?.value
        let session = try #require(h.session)

        await session.reconnect()
        #expect(startCount(h.gateway) == 2)
        #expect(!session.isReconnecting)
    }

    // MARK: Sign-out ordering

    /// Snapshot taken by a store hook.
    final class Recorder: Sendable {
        private let storage = Mutex<[String]>([])
        var value: [String] { storage.withLock { $0 } }
        func set(_ calls: [String]) { storage.withLock { $0 = calls } }
    }

    @Test func signOutRevokesTheSessionStoreStopsTheGatewayThenClearsTheKeychain() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        await h.session?.startTask?.value
        let hook = try #require(h.hooks.withLock { $0.last })

        // While the session is alive its client may persist refreshed tokens.
        try hook.store.save(FakeAuth.account)
        #expect(h.store.events == ["save"])

        let recorder = Recorder()
        let gateway = h.gateway
        h.store.state.withLock { $0.onClear = { recorder.set(gateway.lifecycleCalls) } }
        await h.session?.settings.confirmSignOut()

        #expect(recorder.value == ["start", "stop"], "the gateway must be stopped before the Keychain is cleared")
        #expect(h.store.events == ["save", "clear"])
        #expect(h.store.account == nil)

        // A refresh that completes after sign-out cannot resurrect the account.
        try hook.store.save(FakeAuth.account)
        #expect(h.store.account == nil)
        #expect(h.store.events == ["save", "clear"])
    }

    @Test func expiryUsesTheSameOrdering() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        await h.session?.startTask?.value
        let recorder = Recorder()
        let gateway = h.gateway
        h.store.state.withLock { $0.onClear = { recorder.set(gateway.lifecycleCalls) } }
        let hook = try #require(h.hooks.withLock { $0.last })

        hook.onSessionExpired()
        #expect(await eventually { h.session == nil && h.store.clearCount == 1 })
        #expect(recorder.value == ["start", "stop"])
        try hook.store.save(FakeAuth.account)
        #expect(h.store.account == nil)
    }

    // MARK: Session wiring

    @Test func connectionStatesReachTheStatusModel() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let session = try #require(h.session)
        #expect(await eventually { session.status.state == .connected })

        h.gateway.setConnectionState(.reconnecting(attempt: 2, retryIn: 2))
        #expect(await eventually { session.status.state == .reconnecting(attempt: 2, retryIn: 2) })
        h.gateway.setConnectionState(.connected)
        #expect(await eventually { session.status.state == .connected })
    }

    @Test func beginIsIdempotent() async throws {
        let h = Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let session = try #require(h.session)
        session.begin()
        session.begin()
        await session.startTask?.value
        #expect(h.gateway.lifecycleCalls == ["start"])
    }
}
