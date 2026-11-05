import Foundation
import HermesCore
import Synchronization
import Testing
@testable import Hermes

@MainActor
struct SettingsViewModelTests {
    private func makePreferences() -> Preferences {
        Preferences(defaults: TestDefaults.make())
    }

    private func makeModel(
        account: Account = FakeAuth.account,
        dashboard: FakeDashboard = FakeDashboard(),
        signOut: @escaping () async -> Void = {}
    ) -> (SettingsViewModel, FakeDashboard) {
        let model = SettingsViewModel(
            account: account, dashboard: dashboard, preferences: makePreferences(),
            catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral(), signOut: signOut
        )
        return (model, dashboard)
    }

    @Test func loadFillsAccountServerAndModelFacts() async {
        let (model, _) = makeModel()
        #expect(model.hermesVersion == nil)
        await model.load()

        #expect(model.accountName == "Tester")
        #expect(model.providerName == "basic")
        #expect(model.serverURL == "http://127.0.0.1:9119")
        #expect(model.hermesVersion == "0.22.7")
        #expect(model.modelName == "anthropic/claude-opus-4.6")
        #expect(!model.isLoading)
    }

    @Test func eachRequestFailsIndependently() async {
        let dashboard = FakeDashboard()
        dashboard.update {
            $0.meResult = .failure(DashboardError.unreachable("x"))
            $0.modelInfoResult = .failure(DashboardError.http(status: 500, detail: nil))
        }
        let (model, _) = makeModel(dashboard: dashboard)
        await model.load()

        #expect(model.hermesVersion == "0.22.7", "status still answered")
        #expect(model.modelName == nil)
        // Falls back to what the sign-in stored.
        #expect(model.accountName == "Tester")
        #expect(model.providerName == "basic")
    }

    @Test func aFailedReloadKeepsThePreviousValues() async {
        let (model, dashboard) = makeModel()
        await model.load()
        dashboard.update { $0.statusResult = .failure(DashboardError.unreachable("x")) }
        await model.load()
        #expect(model.hermesVersion == "0.22.7")
    }

    @Test func accountNameFallsBackThroughIdentityThenStoredNameThenUserID() async {
        let dashboard = FakeDashboard()
        dashboard.update { $0.meResult = .success(UserIdentity(userID: "u-1", email: "me@example.com", displayName: "", provider: nil)) }
        var account = FakeAuth.account
        account.displayName = nil
        let (model, _) = makeModel(account: account, dashboard: dashboard)

        #expect(model.accountName == "Signed in", "before anything loaded")
        await model.load()
        #expect(model.accountName == "u-1")
        #expect(model.accountDetail == "me@example.com")
    }

    @Test func sessionTokenAccountsShowTheTokenProvider() {
        let account = Account(server: FakeAuth.server, credential: .sessionToken("t"), displayName: nil)
        let (model, _) = makeModel(account: account)
        #expect(model.providerName == "Session token")
    }

    // MARK: Sign out

    @Test func signOutAsksForConfirmationBeforeDoingAnything() async {
        let count = Mutex(0)
        let (model, _) = makeModel { count.withLock { $0 += 1 } }
        model.requestSignOut()
        #expect(model.isConfirmingSignOut)
        #expect(count.withLock { $0 } == 0)
    }

    @Test func confirmingSignOutRunsTheActionOnceEvenWhenTappedTwice() async {
        let count = Mutex(0)
        let gate = AsyncGate()
        let (model, _) = makeModel {
            count.withLock { $0 += 1 }
            await gate.wait()
        }
        model.requestSignOut()

        let first = Task { await model.confirmSignOut() }
        #expect(await eventually { gate.waiterCount == 1 })
        #expect(model.isSigningOut)
        #expect(!model.isConfirmingSignOut)

        await model.confirmSignOut()
        gate.open()
        await first.value
        #expect(count.withLock { $0 } == 1)
        #expect(!model.isSigningOut)
    }
}
