import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Settings → Default model: `POST /api/model/set`, the confirm flow and what the form shows afterwards.
@MainActor
struct DefaultModelTests {
    private let sonnet = ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6")

    private func makeModel() -> (SettingsViewModel, FakeDashboard) {
        let dashboard = FakeDashboard()
        let preferences = Preferences(defaults: UserDefaults(suiteName: "DefaultModelTests-\(UUID().uuidString)")!)
        return (SettingsViewModel(account: FakeAuth.account, dashboard: dashboard, preferences: preferences, signOut: {}), dashboard)
    }

    @Test func theDefaultShowsAsAFriendlyNameAndMarksTheCurrentRow() async {
        let (model, _) = makeModel()
        #expect(model.defaultModelTitle == nil)
        await model.load()
        #expect(model.defaultModelTitle == "Opus 4.6")   // "anthropic/claude-opus-4.6"
        #expect(model.defaultModelSelection == CurrentModel(provider: "auto", model: "anthropic/claude-opus-4.6"))
    }

    @Test func pickingADefaultPostsItAndReloadsTheFacts() async {
        let (model, dashboard) = makeModel()
        await model.load()
        dashboard.update {
            $0.modelInfoResult = .success(ModelInfo(model: "claude-sonnet-4-6", provider: "anthropic", effectiveContextLength: 200_000))
        }

        await model.pickDefaultModel(sonnet)

        let requests = dashboard.state.withLock { $0.setDefaultModelRequests.map { "\($0.provider)/\($0.model)/\($0.confirm)" } }
        #expect(requests == ["anthropic/claude-sonnet-4-6/false"])
        #expect(model.modelName == "claude-sonnet-4-6")
        #expect(model.defaultModelTitle == "Sonnet 4.6")
        #expect(model.contextLength == "\(200_000.formatted()) tokens")
        // The catalog is refetched so its `model` (the default) is current too.
        #expect(dashboard.calls.filter { $0 == "modelOptions" }.count == 1)
        #expect(model.defaultModelError == nil)
        #expect(!model.isSavingDefaultModel)
    }

    @Test func aGuardedDefaultAsksFirstAndThePostIsRepeatedWithTheFlag() async {
        let (model, dashboard) = makeModel()
        await model.load()
        dashboard.update {
            $0.setDefaultModelResults = [
                .success(.confirmationRequired(message: "Sonnet is billed per token.")),
                .success(.applied(model: "claude-sonnet-4-6", deferred: false)),
            ]
        }

        await model.pickDefaultModel(sonnet)
        #expect(model.defaultModelConfirmation?.message == "Sonnet is billed per token.")
        #expect(model.defaultModelTitle == "Opus 4.6", "nothing changed before the user agrees")

        dashboard.update {
            $0.modelInfoResult = .success(ModelInfo(model: "claude-sonnet-4-6", provider: "anthropic", effectiveContextLength: nil))
        }
        await model.confirmDefaultModel()
        #expect(model.defaultModelConfirmation == nil)
        #expect(dashboard.state.withLock { $0.setDefaultModelRequests.map(\.confirm) } == [false, true])
        #expect(model.defaultModelTitle == "Sonnet 4.6")
    }

    @Test func decliningTheConfirmationSendsNothingMore() async {
        let (model, dashboard) = makeModel()
        dashboard.update { $0.setDefaultModelResults = [.success(.confirmationRequired(message: "Costs more."))] }
        await model.pickDefaultModel(sonnet)
        model.defaultModelConfirmation = nil   // the alert's Cancel
        await model.confirmDefaultModel()
        #expect(dashboard.state.withLock { $0.setDefaultModelRequests.count } == 1)
    }

    @Test func aSecondConfirmationRequestIsAFailureNotALoop() async {
        let (model, dashboard) = makeModel()
        dashboard.update { $0.setDefaultModelResults = [.success(.confirmationRequired(message: "Costs more."))] }
        await model.pickDefaultModel(sonnet)
        await model.confirmDefaultModel()
        #expect(model.defaultModelConfirmation == nil)
        #expect(model.defaultModelError?.contains("asked for confirmation again") == true)
        #expect(dashboard.state.withLock { $0.setDefaultModelRequests.count } == 2)
    }

    @Test func aFailedChangeSaysSoAndKeepsTheOldDefault() async {
        let (model, dashboard) = makeModel()
        await model.load()
        dashboard.update { $0.setDefaultModelResults = [.failure(DashboardError.http(status: 503, detail: "Restart required"))] }
        await model.pickDefaultModel(sonnet)
        #expect(model.defaultModelError == "Couldn't change the default model. Restart required")
        #expect(model.defaultModelTitle == "Opus 4.6")
    }
}
