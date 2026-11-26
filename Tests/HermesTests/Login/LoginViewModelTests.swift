import Foundation
import HermesCore
import Synchronization
import Testing
@testable import Hermes

@MainActor
struct LoginViewModelTests {
    /// Collects accounts handed to `onSignedIn`.
    final class SignedIn: Sendable {
        private let accounts = Mutex<[Account]>([])
        var all: [Account] { accounts.withLock { $0 } }
        func record(_ account: Account) { accounts.withLock { $0.append(account) } }
    }

    func makeModel(
        auth: FakeAuth = FakeAuth(),
        url: String = "",
        sleeper: ManualSleeper = ManualSleeper(),
        signedIn: SignedIn = SignedIn(),
        proxy: FakeProxyPresenter = FakeProxyPresenter(),
        browser: FakePresenter = FakePresenter()
    ) -> (LoginViewModel, FakeAuth, ManualSleeper, SignedIn) {
        let model = LoginViewModel(
            auth: auth,
            presenter: browser,
            proxyPresenter: proxy,
            initialURL: url,
            debounce: .milliseconds(600),
            sleep: sleeper.sleep
        ) { account in signedIn.record(account) }
        return (model, auth, sleeper, signedIn)
    }

    // MARK: Discovery

    @Test func continueDiscoversPasswordMethod() async throws {
        let (model, auth, _, _) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()

        #expect(auth.calls.contains("discover(http://127.0.0.1:9119)"))
        let discovery = try #require(model.discovery)
        #expect(discovery.passwordProviders.map(\.name) == ["basic"])
        #expect(model.stage == .methods(FakeAuth.discovery()))
        #expect(model.errorMessage == nil)
    }

    @Test func unreachableGatewayShowsTheDocumentedMessage() async {
        let auth = FakeAuth()
        auth.update { $0.discoverResult = .failure(DashboardError.unreachable("offline")) }
        let (model, _, _, _) = makeModel(auth: auth)
        model.urlText = "http://192.168.1.5:9119"
        await model.continueTapped()

        #expect(model.stage == .address)
        #expect(
            model.errorMessage == "Hermes can't reach that address. Check the URL and that the other computer is running Hermes — "
                + "sign-in options appear once it answers."
        )
    }

    @Test func unparseableTextStillEnablesContinueAndExplainsOnTap() async {
        let (model, auth, _, _) = makeModel()
        model.urlText = "http://"
        #expect(model.canContinue)
        await model.continueTapped()
        #expect(model.errorMessage == "That doesn't look like a valid gateway URL.")
        #expect(auth.calls.isEmpty)
    }

    @Test func plainHTTPToARemoteHostIsRefusedWithoutAnyRequest() async {
        let (model, auth, _, _) = makeModel()
        model.urlText = "http://gateway.example.com"
        #expect(model.canContinue, "a dead button would leave the user without an explanation")
        await model.continueTapped()

        #expect(model.errorMessage == "Use https:// for remote gateways.")
        #expect(auth.calls.isEmpty)
        #expect(model.stage == .address)
    }

    @Test func emptyURLCannotContinue() async {
        let (model, auth, _, _) = makeModel()
        #expect(!model.canContinue)
        await model.continueTapped()
        #expect(model.errorMessage == "Enter your gateway URL.")
        #expect(auth.calls.isEmpty)
    }

    @Test func editingTheURLDropsTheDiscoveredMethodsAndError() async {
        let (model, _, _, _) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        #expect(model.discovery != nil)

        model.urlText = "127.0.0.1:9120"
        #expect(model.stage == .address)
        #expect(model.discovery == nil)
        #expect(model.errorMessage == nil)
    }

    @Test func gateOffGatewayOffersConnectWithoutCredentials() async throws {
        let auth = FakeAuth(discovery: FakeAuth.discovery(authRequired: false, providers: []))
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        let discovery = try #require(model.discovery)
        #expect(!discovery.requiresSignIn)

        await model.connect()
        #expect(auth.calls.last == "connect")
        #expect(signedIn.all == [FakeAuth.account])
    }

    @Test func sessionTokenEntryOpensByItselfWhenItIsTheOnlyMethod() async {
        let auth = FakeAuth(discovery: FakeAuth.discovery(providers: []))
        let (model, _, _, _) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        #expect(!model.showsTokenEntry)
        await model.continueTapped()
        #expect(model.tokenEntryIsOnlyMethod)
        #expect(model.showsTokenEntry)
    }

    @Test func tokenEntryStaysClosedWhenAPasswordFormExists() async {
        let (model, _, _, _) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        #expect(!model.tokenEntryIsOnlyMethod)
        #expect(!model.showsTokenEntry)
    }

    // MARK: Debounced auto-detection

    @Test func autoDetectionWaitsForTheDebounceAndRunsOnce() async {
        let (model, auth, sleeper, _) = makeModel()
        model.urlText = "127.0.0.1:9"   // not yet a plausible host, still parses
        model.urlText = "127.0.0.1:91"
        model.urlText = "127.0.0.1:9119"
        #expect(auth.calls.isEmpty)
        #expect(await eventually { sleeper.pendingCount >= 1 })

        sleeper.releaseAll()
        #expect(await eventually { model.discovery != nil })
        #expect(auth.calls == ["discover(http://127.0.0.1:9119)"])
        #expect(sleeper.requestedDurations.allSatisfy { $0 == .milliseconds(600) })
    }

    @Test func autoDetectionIgnoresImplausibleHosts() async {
        let (model, auth, sleeper, _) = makeModel()
        model.urlText = "h"
        #expect(model.stage == .address)

        // A plausible host right after is the only one that schedules a probe; anything "h" scheduled would have
        // registered its sleep first (main-actor tasks run in order) and shows up in `requestedDurations`.
        model.urlText = "127.0.0.1:9119"
        #expect(await eventually { sleeper.pendingCount >= 1 })
        sleeper.releaseAll()
        #expect(await eventually { model.discovery != nil })
        #expect(sleeper.requestedDurations.count == 1)
        #expect(auth.calls == ["discover(http://127.0.0.1:9119)"])
    }

    @Test func autoDetectionFailureStaysQuiet() async {
        let auth = FakeAuth()
        auth.update { $0.discoverResult = .failure(DashboardError.unreachable("down")) }
        let (model, _, sleeper, _) = makeModel(auth: auth)
        model.urlText = "gateway.example.com"
        #expect(await eventually { sleeper.pendingCount == 1 })
        sleeper.releaseAll()
        #expect(await eventually { auth.calls.count == 1 })
        #expect(await eventually { model.stage == .address })
        #expect(model.errorMessage == nil)
    }

    @Test func prefilledURLStartsDetectionImmediately() async {
        let (model, auth, sleeper, _) = makeModel(url: "http://127.0.0.1:9119")
        model.start()
        #expect(await eventually { model.discovery != nil })
        #expect(auth.calls == ["discover(http://127.0.0.1:9119)"])
        #expect(sleeper.requestedDurations.isEmpty)
    }

    // MARK: Password

    @Test func passwordSignInPassesTrimmedUsernameAndCompletes() async {
        let (model, auth, _, signedIn) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        model.username = "  tester "
        model.password = "secret"
        #expect(model.canSignInWithPassword)

        await model.signInWithPassword()
        #expect(auth.calls.last == "password(basic,tester,secret)")
        #expect(signedIn.all == [FakeAuth.account])
        #expect(model.activity == nil)
        #expect(model.errorMessage == nil)
    }

    @Test func passwordFormNeedsBothFields() async {
        let (model, _, _, _) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        model.username = "tester"
        #expect(!model.canSignInWithPassword)
        model.password = "x"
        #expect(model.canSignInWithPassword)
    }

    @Test(arguments: [
        (AuthError.invalidCredentials, "Incorrect username or password."),
        (AuthError.rateLimited, "Too many login attempts. Try again shortly."),
        (AuthError.cancelled, "The sign-in window closed before authentication completed."),
        (AuthError.insecureServer, "Use https:// for remote gateways."),
        (AuthError.stateMismatch, "Sign-in failed"),
        (AuthError.unknownProvider, "Sign-in failed"),
        (AuthError.unexpected("boom"), "Sign-in failed"),
    ])
    func passwordFailuresMapToCopy(error: AuthError, message: String) async {
        let auth = FakeAuth()
        auth.update { $0.passwordResult = .failure(error) }
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        model.username = "u"
        model.password = "p"

        await model.signInWithPassword()
        #expect(model.errorMessage == message)
        #expect(signedIn.all.isEmpty)
        #expect(model.activity == nil)
    }

    @Test func aNewAttemptClearsThePreviousError() async {
        let auth = FakeAuth()
        auth.update { $0.passwordResult = .failure(AuthError.invalidCredentials) }
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        model.username = "u"
        model.password = "p"
        await model.signInWithPassword()
        #expect(model.errorMessage != nil)

        auth.update { $0.passwordResult = .success(FakeAuth.account) }
        await model.signInWithPassword()
        #expect(model.errorMessage == nil)
        #expect(signedIn.all.count == 1)
    }

    // MARK: Browser and token

    @Test func browserSignInPassesTheProviderName() async {
        let providers = [AuthProviderInfo(name: "self-hosted", displayName: "Company SSO", supportsPassword: false)]
        let auth = FakeAuth(discovery: FakeAuth.discovery(providers: providers))
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()

        await model.signInWithBrowser(provider: providers[0])
        #expect(auth.calls.last == "browser(self-hosted)")
        #expect(signedIn.all == [FakeAuth.account])
    }

    @Test func closingTheBrowserSheetShowsTheCancelMessage() async {
        let providers = [AuthProviderInfo(name: "nous", displayName: "Nous", supportsPassword: false)]
        let auth = FakeAuth(discovery: FakeAuth.discovery(providers: providers))
        auth.update { $0.browserResult = .failure(AuthError.cancelled) }
        let (model, _, _, signedIn) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()

        await model.signInWithBrowser(provider: providers[0])
        #expect(model.errorMessage == "The sign-in window closed before authentication completed.")
        #expect(signedIn.all.isEmpty)
    }

    @Test func aPasswordOnlyGatewayStillOffersTheBrowserRoute() async throws {
        let (model, auth, _, signedIn) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()

        let option = try #require(model.browserOptions.first)
        #expect(model.browserOptions.count == 1)
        #expect(option.title == "Sign in with browser")
        #expect(option.provider.name == "basic")

        await model.signInWithBrowser(provider: option.provider)
        #expect(auth.calls.last == "browser(basic)")
        #expect(signedIn.all == [FakeAuth.account])
    }

    @Test func interactiveProvidersComeFirstAndPasswordProviderGetsTheGenericBrowserButton() async {
        let providers = [
            AuthProviderInfo(name: "basic", displayName: "Username & Password", supportsPassword: true),
            AuthProviderInfo(name: "nous", displayName: "Nous Research", supportsPassword: false),
        ]
        let auth = FakeAuth(discovery: FakeAuth.discovery(providers: providers))
        let (model, _, _, _) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()

        #expect(model.browserOptions.map(\.title) == ["Sign in with Nous Research", "Sign in with browser"])
    }

    @Test func aGatewayWithoutAuthOffersNoBrowserRoute() async {
        let auth = FakeAuth(discovery: FakeAuth.discovery(authRequired: false))
        let (model, _, _, _) = makeModel(auth: auth)
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        #expect(model.browserOptions.isEmpty)
    }

    @Test func tokenSignInTrimsWhitespace() async {
        let (model, auth, _, signedIn) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        model.sessionToken = "  abc123\n"
        #expect(model.canSignInWithToken)

        await model.signInWithToken()
        #expect(auth.calls.last == "token(abc123)")
        #expect(signedIn.all.count == 1)
    }

    @Test func emptyTokenCannotBeSubmitted() async {
        let (model, auth, _, _) = makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        model.sessionToken = "   "
        #expect(!model.canSignInWithToken)
        await model.signInWithToken()
        #expect(!auth.calls.contains { $0.hasPrefix("token") })
    }

    // MARK: Error copy

    @Test func errorCopyCoversTransportAndAddressErrors() {
        #expect(LoginViewModel.message(for: DashboardError.unreachable("x")) == LoginViewModel.Message.unreachable)
        #expect(LoginViewModel.message(for: URLError(.cannotConnectToHost)) == LoginViewModel.Message.unreachable)
        #expect(LoginViewModel.message(for: ServerAddressError.invalid) == "That doesn't look like a valid gateway URL.")
        #expect(LoginViewModel.message(for: ServerAddressError.insecureRemote(host: "x.com")) == "Use https:// for remote gateways.")
        #expect(LoginViewModel.message(for: AuthError.sessionExpired) == "Your session expired. Sign in again.")
        #expect(LoginViewModel.message(for: AuthError.providerUnavailable("basic")) == LoginViewModel.Message.providerUnavailable)
        #expect(LoginViewModel.message(for: CocoaError(.fileReadUnknown)) == "Sign-in failed")
    }

    @Test func noticeIsShownUntilTheUserEditsTheURL() {
        let model = LoginViewModel(
            auth: FakeAuth(), presenter: FakePresenter(), proxyPresenter: FakeProxyPresenter(), initialURL: "http://127.0.0.1:9119",
            notice: "Your session expired. Sign in again.", sleep: noSleep
        ) { _ in }
        #expect(model.errorMessage == "Your session expired. Sign in again.")
        model.urlText = "http://127.0.0.1:9120"
        #expect(model.errorMessage == nil)
    }

    /// The expired session brings the user here with the address prefilled: the detection that starts by itself must not
    /// wipe the reason they are looking at a sign-in screen (it did, on every expiry that is not behind a proxy).
    @Test func noticeSurvivesTheDetectionOfThePrefilledAddress() async {
        let model = LoginViewModel(
            auth: FakeAuth(), presenter: FakePresenter(), proxyPresenter: FakeProxyPresenter(), initialURL: "http://127.0.0.1:9119",
            notice: "Your session expired. Sign in again.", sleep: noSleep
        ) { _ in }
        model.start()
        #expect(await eventually { model.discovery != nil })
        #expect(model.errorMessage == "Your session expired. Sign in again.")
        model.urlText = "http://127.0.0.1:9120"
        #expect(model.errorMessage == nil, "editing the address is the user's answer: the notice is done")
    }

    @Test func noticeGoesWhenTheUserSignsIn() async {
        let signedIn = SignedIn()
        let model = LoginViewModel(
            auth: FakeAuth(), presenter: FakePresenter(), proxyPresenter: FakeProxyPresenter(), initialURL: "http://127.0.0.1:9119",
            notice: "Your session expired. Sign in again.", sleep: noSleep
        ) { account in signedIn.record(account) }
        model.start()
        #expect(await eventually { model.discovery != nil })
        model.username = "tester"
        model.password = "pw"
        await model.signInWithPassword()
        #expect(model.errorMessage == nil)
        await model.continueTapped()
        #expect(model.errorMessage == nil, "a notice that was answered does not come back with the next detection")
    }
}
