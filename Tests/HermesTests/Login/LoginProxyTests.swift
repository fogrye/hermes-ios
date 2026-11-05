import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Sign-in behind an auth proxy (see `LoginViewModelTests` for the plain flows and `makeModel`).
extension LoginViewModelTests {
    // MARK: Sign-in proxy

    /// A gateway behind Authelia: discovery without cookies hits the proxy, with them it sees Hermes.
    private func proxiedAuth(through discovery: AuthDiscovery = FakeAuth.discovery()) -> FakeAuth {
        let auth = FakeAuth()
        auth.update {
            $0.discoverResult = .success(FakeAuth.proxyDiscovery())
            $0.proxiedDiscoverResult = .success(discovery)
        }
        return auth
    }

    @Test func aProxiedGatewayOffersTheProxySignInInsteadOfHermesMethods() async throws {
        let (model, _, _, _) = makeModel(auth: proxiedAuth())
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()

        let proxied = try #require(model.proxyDiscovery)
        #expect(proxied.proxyLoginURL?.host == "auth.example.com")
        #expect(model.discovery == nil)
        #expect(model.browserOptions.isEmpty)
        #expect(!model.isSignedInToProxy)
        #expect(model.errorMessage == nil)
    }

    @Test func signingInToTheProxyPresentsTheGatewayURLThenContinuesDiscoveryThroughIt() async throws {
        let proxy = FakeProxyPresenter()
        let auth = proxiedAuth()
        let (model, _, _, signedIn) = makeModel(auth: auth, proxy: proxy)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()

        #expect(proxy.urls == [FakeAuth.server.baseURL])
        #expect(auth.calls == [
            "discover(http://127.0.0.1:9119)",
            "proxy(http://127.0.0.1:9119)",
            "discover(http://127.0.0.1:9119)@[authelia_session]",
        ])
        let discovery = try #require(model.discovery)
        #expect(discovery.passwordProviders.map(\.name) == ["basic"])
        #expect(model.isSignedInToProxy)
        #expect(model.activity == nil)
        #expect(model.errorMessage == nil)
        #expect(signedIn.all.isEmpty, "the proxy is not the Hermes sign-in")
    }

    @Test func everyHermesSignInFlowGoesThroughTheProxyCookies() async throws {
        let providers = [
            AuthProviderInfo(name: "basic", displayName: "Username & Password", supportsPassword: true),
            AuthProviderInfo(name: "nous", displayName: "Nous", supportsPassword: false),
        ]
        let auth = proxiedAuth(through: FakeAuth.discovery(providers: providers))
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()

        model.username = "tester"
        model.password = "pw"
        await model.signInWithPassword()
        await model.signInWithBrowser(provider: providers[1])
        model.sessionToken = "tok"
        await model.signInWithToken()
        await model.connect()

        #expect(Array(auth.calls.suffix(4)) == [
            "password(basic,tester,pw)@[authelia_session]",
            "browser(nous)@[authelia_session]",
            "token(tok)@[authelia_session]",
            "connect@[authelia_session]",
        ])
        #expect(signedIn.all.count == 4)
    }

    @Test func aGateOffGatewayBehindAProxyConnectsThroughTheCookies() async throws {
        let auth = proxiedAuth(through: FakeAuth.discovery(authRequired: false, providers: []))
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()
        #expect(try #require(model.discovery).requiresSignIn == false)

        await model.connect()
        #expect(auth.calls.last == "connect@[authelia_session]")
        #expect(signedIn.all.count == 1)
    }

    @Test func closingTheProxySheetKeepsTheProxyCardAndExplains() async {
        let proxy = FakeProxyPresenter(result: .failure(AuthError.cancelled))
        let (model, _, _, _) = makeModel(auth: proxiedAuth(), proxy: proxy)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()

        #expect(model.proxyDiscovery != nil)
        #expect(!model.isSignedInToProxy)
        #expect(model.errorMessage == "The sign-in window closed before authentication completed.")
        #expect(model.activity == nil)
    }

    @Test func aProxyThatRejectsTheCookiesIsReportedAndKeepsTheProxyCard() async {
        let proxy = FakeProxyPresenter(result: .failure(AuthError.proxySignInFailed))
        let (model, _, _, _) = makeModel(auth: proxiedAuth(), proxy: proxy)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()

        #expect(model.errorMessage == "The sign-in proxy didn't accept the sign-in. Try again.")
        #expect(model.proxyDiscovery != nil)
    }

    @Test func discoveryStillHittingTheProxyAfterSigningInIsAFailure() async {
        let auth = FakeAuth()
        auth.update {
            $0.discoverResult = .success(FakeAuth.proxyDiscovery())
            $0.proxiedDiscoverResult = .success(FakeAuth.proxyDiscovery())
        }
        let (model, _, _, _) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()

        #expect(model.errorMessage == "The sign-in proxy didn't accept the sign-in. Try again.")
        #expect(model.proxyDiscovery != nil)
        #expect(!model.isSignedInToProxy)
    }

    @Test func theProxyDroppingTheSessionMidSignInSendsTheUserBackToTheProxyCard() async throws {
        let auth = proxiedAuth()
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()
        auth.update { $0.passwordResult = .failure(AuthError.sessionExpired) }
        model.username = "tester"
        model.password = "pw"
        await model.signInWithPassword()

        #expect(model.proxyDiscovery != nil)
        #expect(!model.isSignedInToProxy)
        #expect(model.errorMessage == "Your sign-in proxy session expired. Sign in to the proxy again.")
        #expect(signedIn.all.isEmpty)
    }

    @Test func editingTheURLForgetsTheProxySession() async {
        let auth = proxiedAuth()
        let (model, _, _, _) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()
        #expect(model.isSignedInToProxy)

        model.urlText = "127.0.0.1:9120"
        #expect(!model.isSignedInToProxy)
        #expect(model.stage == .address)
    }

    @Test func theProxyButtonIsInertWhileBusyOrOutsideTheProxyStage() async {
        let proxy = FakeProxyPresenter()
        let (model, auth, _, _) = makeModel(proxy: proxy)   // a plain gateway
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()
        #expect(proxy.urls.isEmpty)
        #expect(auth.calls == ["discover(http://127.0.0.1:9119)"])
    }

    @Test func proxyErrorCopyIsClear() {
        #expect(LoginViewModel.message(for: AuthError.proxySignInFailed) == LoginViewModel.Message.proxyRejected)
        #expect(LoginViewModel.Message.proxyRejected == "The sign-in proxy didn't accept the sign-in. Try again.")
    }

    // MARK: Hermes browser sign-in behind a proxy

    var authelia: AuthProviderInfo { AuthProviderInfo(name: "authelia", displayName: "Authelia", supportsPassword: false) }

    @Test func behindAProxyTheBrowserSignInRunsInTheProxyWebViewNotTheSystemBrowser() async throws {
        let providers = [AuthProviderInfo(name: "basic", displayName: "Username & Password", supportsPassword: true), authelia]
        let proxy = FakeProxyPresenter()
        let system = FakePresenter()
        let auth = proxiedAuth(through: FakeAuth.discovery(providers: providers))
        let (model, _, _, signedIn) = makeModel(auth: auth, proxy: proxy, browser: system)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()
        #expect(proxy.browserURLs.isEmpty, "a password provider exists: nothing starts by itself")

        await model.signInWithBrowser(provider: authelia)
        #expect(proxy.browserURLs == [FakeAuth.server.baseURL])
        #expect(system.urls.isEmpty)
        #expect(auth.calls.last == "browser(authelia)@[authelia_session]")
        #expect(signedIn.all.count == 1)
    }

    @Test func withoutAProxyTheSystemBrowserIsUsed() async {
        let proxy = FakeProxyPresenter()
        let system = FakePresenter()
        let auth = FakeAuth(discovery: FakeAuth.discovery(providers: [authelia]))
        let (model, _, _, _) = makeModel(auth: auth, proxy: proxy, browser: system)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInWithBrowser(provider: authelia)

        #expect(system.urls == [FakeAuth.server.baseURL])
        #expect(proxy.browserURLs.isEmpty)
    }

    @Test func theOnlyBrowserProviderStartsRightAfterTheProxyStep() async throws {
        let proxy = FakeProxyPresenter()
        let auth = proxiedAuth(through: FakeAuth.discovery(providers: [authelia]))
        let (model, _, _, signedIn) = makeModel(auth: auth, proxy: proxy)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()

        #expect(auth.calls == [
            "discover(http://127.0.0.1:9119)",
            "proxy(http://127.0.0.1:9119)",
            "discover(http://127.0.0.1:9119)@[authelia_session]",
            "browser(authelia)@[authelia_session]",
        ])
        #expect(proxy.browserURLs.count == 1)
        #expect(signedIn.all == [FakeAuth.account])
        #expect(model.activity == nil)
    }

    @Test func aFailedAutomaticBrowserSignInLeavesTheButtonToRetry() async throws {
        let auth = proxiedAuth(through: FakeAuth.discovery(providers: [authelia]))
        auth.update { $0.browserResult = .failure(AuthError.cancelled) }
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        await model.signInThroughProxy()

        #expect(signedIn.all.isEmpty)
        #expect(model.errorMessage == "The sign-in window closed before authentication completed.")
        #expect(model.browserOptions.map(\.provider.name) == ["authelia"])
        #expect(model.isSignedInToProxy)
    }

    @Test func nothingStartsAutomaticallyWhenThereIsAChoiceOrNoSignInIsNeeded() {
        let password = AuthProviderInfo(name: "basic", displayName: "Username & Password", supportsPassword: true)
        let second = AuthProviderInfo(name: "nous", displayName: "Nous", supportsPassword: false)
        #expect(LoginViewModel.onlyBrowserProvider(in: FakeAuth.discovery(providers: [authelia]))?.name == "authelia")
        #expect(LoginViewModel.onlyBrowserProvider(in: FakeAuth.discovery(providers: [authelia, second])) == nil)
        #expect(LoginViewModel.onlyBrowserProvider(in: FakeAuth.discovery(providers: [password, authelia])) == nil)
        #expect(LoginViewModel.onlyBrowserProvider(in: FakeAuth.discovery(authRequired: false, providers: [authelia])) == nil)
        #expect(LoginViewModel.onlyBrowserProvider(in: FakeAuth.discovery(providers: [])) == nil)
    }
}
