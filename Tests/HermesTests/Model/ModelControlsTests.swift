import Foundation
import HermesCore
import Testing
@testable import Hermes

@MainActor
struct ModelControlsTests {
    private struct Rig {
        let controls: ModelControls
        let gateway: FakeGateway
        let dashboard: FakeDashboard
        let catalog: ModelCatalog
        let sleeper: ManualSleeper
    }

    private let sonnet = ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6")
    private let opus = ModelSelection(provider: "anthropic", model: "claude-opus-5")

    /// A chat on `claude-opus-5` whose session is `runtime` (`nil`: no session yet).
    private func makeRig(runtime: String? = "rt1", model: String? = "claude-opus-5", loadCatalog: Bool = true) async -> Rig {
        let gateway = FakeGateway()
        let dashboard = FakeDashboard()
        let catalog = ModelCatalog(dashboard: dashboard)
        if loadCatalog { await catalog.load(profile: nil) }
        let sleeper = ManualSleeper()
        let controls = ModelControls(
            catalog: catalog, filter: .ephemeral(), profile: nil, gateway: gateway, model: model, sleep: sleeper.sleep
        )
        controls.adopt(model: model, provider: "anthropic", reasoningEffort: nil, fast: nil)
        controls.resolveRuntime = { runtime }
        return Rig(controls: controls, gateway: gateway, dashboard: dashboard, catalog: catalog, sleeper: sleeper)
    }

    /// A pick the busy server stores for the next turn.
    private func pickMidTurn(_ selection: ModelSelection, on rig: Rig) async {
        rig.gateway.update { $0.setModelResults = [.success(.applied(model: selection.model, deferred: true))] }
        await rig.controls.pick(selection)
    }

    private func report(_ model: String?, to controls: ModelControls) {
        controls.adopt(model: model, provider: model == nil ? nil : "anthropic", reasoningEffort: nil, fast: nil)
    }

    private func snapshot(running: Bool, model: String) -> LiveSession {
        LiveSession(
            runtimeID: "rt1", storedID: "st", running: running, model: model, provider: "anthropic",
            reasoningEffort: "medium", fast: false
        )
    }

    // MARK: Model

    @Test func aPickShowsAtOnceAndIsSentAsASessionSwitch() async {
        let rig = await makeRig()
        let gate = AsyncGate()
        rig.gateway.update { $0.setModelGate = gate }

        let task = Task { await rig.controls.pick(sonnet) }
        #expect(await eventually { rig.gateway.calls.contains("setModel(rt1,anthropic,claude-sonnet-4-6,false)") })
        // Not answered yet, and the screen already shows the pick.
        #expect(rig.controls.model == "claude-sonnet-4-6")
        #expect(rig.controls.pillLabel == "Sonnet 4.6")
        gate.open()
        await task.value
        #expect(rig.controls.model == "claude-sonnet-4-6")
        #expect(rig.controls.message == nil)
    }

    @Test func aRefusedPickRollsBackAndSaysWhy() async {
        let rig = await makeRig()
        rig.gateway.update { $0.setModelResults = [.failure(GatewayError.rpc(code: 4002, message: "unknown model"))] }
        await rig.controls.pick(sonnet)
        #expect(rig.controls.model == "claude-opus-5")
        #expect(rig.controls.provider == "anthropic")
        let message = rig.controls.message
        #expect(message?.isInfo == false)
        #expect(message?.text.contains("unknown model") == true)
    }

    @Test(arguments: [
        ("model_resolution_failed", "Hermes can't find that model on its provider. It may have been removed; pick another."),
        ("revision_conflict", "The chat changed while the model was being switched. Try again."),
        ("session_busy", "Hermes is working. Switch the model when the turn ends."),
        ("permission_denied", "This account isn't allowed to change the model of this chat."),
        ("not_found", "Hermes couldn't find this chat on the server. Reopen the chat and try again."),
        ("session_deleted", "This chat was deleted on the server."),
        ("something_new_in_a_later_server", "Hermes didn't accept the change."),
    ])
    func aSessionRefusalRollsBackAndNeverShowsTheWireCode(reason: String, words: String) async {
        let rig = await makeRig()
        rig.gateway.update { $0.setModelResults = [.failure(SessionMutationRefusal(reason: reason))] }
        await rig.controls.pick(sonnet)
        #expect(rig.controls.model == "claude-opus-5")
        #expect(rig.controls.provider == "anthropic")
        #expect(rig.controls.message?.isInfo == false)
        #expect(rig.controls.message?.text == "Couldn't switch the model. \(words)")
        #expect(rig.controls.message?.text.contains(reason) == false)
    }

    @Test func aGuardedModelAsksThenAppliesWhenConfirmed() async {
        let rig = await makeRig()
        rig.gateway.update {
            $0.setModelResults = [
                .success(.confirmationRequired(message: "Sonnet costs more.")),
                .success(.applied(model: "claude-sonnet-4-6", deferred: false)),
            ]
        }

        await rig.controls.pick(sonnet)
        #expect(rig.controls.model == "claude-opus-5", "nothing changed yet")
        #expect(rig.controls.confirmation?.message == "Sonnet costs more.")
        #expect(rig.controls.confirmation?.selection == sonnet)

        // SwiftUI clears the presenting binding as the alert button is tapped, before the action runs.
        guard let asked = rig.controls.confirmation else { return }
        rig.controls.confirmation = nil
        await rig.controls.confirmPendingModel(asked)
        #expect(rig.controls.confirmation == nil)
        #expect(rig.controls.model == "claude-sonnet-4-6")
        #expect(rig.gateway.calls.filter { $0.hasPrefix("setModel") } == [
            "setModel(rt1,anthropic,claude-sonnet-4-6,false)", "setModel(rt1,anthropic,claude-sonnet-4-6,true)",
        ])
    }

    @Test func aSecondConfirmationRequestIsAFailureNotALoop() async {
        let rig = await makeRig()
        rig.gateway.update { $0.setModelResults = [.success(.confirmationRequired(message: "Costs more."))] }
        await rig.controls.pick(sonnet)
        guard let asked = rig.controls.confirmation else { return }
        rig.controls.confirmation = nil
        await rig.controls.confirmPendingModel(asked)
        #expect(rig.controls.confirmation == nil)
        #expect(rig.controls.model == "claude-opus-5")
        #expect(rig.controls.message?.isInfo == false)
        #expect(rig.gateway.calls.filter { $0.hasPrefix("setModel") }.count == 2)
    }

    @Test func aFailedConfirmedSwitchRollsBackAndSaysWhy() async {
        let rig = await makeRig()
        rig.gateway.update {
            $0.setModelResults = [
                .success(.confirmationRequired(message: "This session holds ~150,000 tokens.")),
                .failure(GatewayError.rpc(code: 5000, message: "context too large")),
            ]
        }
        await rig.controls.pick(sonnet)
        guard let asked = rig.controls.confirmation else { return }
        rig.controls.confirmation = nil
        await rig.controls.confirmPendingModel(asked)
        #expect(rig.controls.model == "claude-opus-5")
        #expect(rig.controls.message?.isInfo == false)
        #expect(rig.controls.message?.text.contains("context too large") == true)
    }

    @Test func aPickDuringATurnIsQueuedForTheNextOne() async {
        let rig = await makeRig()
        rig.gateway.update { $0.setModelResults = [.success(.applied(model: "claude-sonnet-4-6", deferred: true))] }
        await rig.controls.pick(sonnet)
        #expect(rig.controls.model == "claude-sonnet-4-6", "the pick stays shown")
        #expect(rig.controls.message?.isInfo == true)
        #expect(rig.controls.message?.text == "Sonnet 4.6 applies from the next turn.")
    }

    @Test func theRunningTurnsReportsDoNotUndoADeferredPick() async {
        let rig = await makeRig()
        await pickMidTurn(sonnet, on: rig)

        // Hermes 1.1.2 names the old model until the turn has settled, on attach too.
        report("claude-opus-5", to: rig.controls)
        rig.controls.adopt(snapshot(running: true, model: "claude-opus-5"))
        #expect(rig.controls.model == "claude-sonnet-4-6")
        // The settle: `message.complete`, then frames of the old model and of none, then the new one.
        rig.controls.turnEnded()
        report("claude-opus-5", to: rig.controls)
        report(nil, to: rig.controls)
        #expect(rig.controls.model == "claude-sonnet-4-6")
        report("claude-sonnet-4-6", to: rig.controls)
        // Landed: the old model named from now on is a switch made elsewhere.
        report("claude-opus-5", to: rig.controls)
        #expect(rig.controls.model == "claude-opus-5")
    }

    @Test func fromTheTurnAfterADeferredPickTheServerIsBelievedAgain() async {
        let rig = await makeRig()
        await pickMidTurn(sonnet, on: rig)

        // The running turn's own start, arriving late, is not the next turn.
        rig.controls.turnStarted()
        report("claude-opus-5", to: rig.controls)
        #expect(rig.controls.model == "claude-sonnet-4-6")

        rig.controls.turnEnded()
        rig.controls.turnStarted()
        report("claude-opus-5", to: rig.controls)
        #expect(rig.controls.model == "claude-opus-5", "the server kept the old model")
    }

    @Test func aThirdModelFromTheServerWinsAtOnce() async {
        let rig = await makeRig()
        await pickMidTurn(sonnet, on: rig)
        report("claude-opus-5", to: rig.controls)
        #expect(rig.controls.model == "claude-sonnet-4-6")
        report("claude-haiku-4-5", to: rig.controls)
        #expect(rig.controls.model == "claude-haiku-4-5")
    }

    @Test func laterPicksStillReplaceTheModelTheServerRuns() async {
        let rig = await makeRig()
        await pickMidTurn(sonnet, on: rig)
        await pickMidTurn(ModelSelection(provider: "anthropic", model: "claude-haiku-4-5"), on: rig)
        report("claude-opus-5", to: rig.controls)
        #expect(rig.controls.model == "claude-haiku-4-5")

        rig.gateway.update { $0.setModelResults = [.failure(GatewayError.rpc(code: 4002, message: "unknown model"))] }
        await rig.controls.pick(sonnet)
        report("claude-opus-5", to: rig.controls)
        #expect(rig.controls.model == "claude-haiku-4-5", "a refused pick leaves the pending one")

        // Back to the model that runs: nothing is pending any more.
        await pickMidTurn(opus, on: rig)
        report("claude-sonnet-4-6", to: rig.controls)
        #expect(rig.controls.model == "claude-sonnet-4-6")
    }

    @Test func aChatReopenedMidTurnKeepsShowingThePendingPick() async throws {
        let rig = await makeRig()
        await pickMidTurn(sonnet, on: rig)
        let stored = try JSONEncoder().encode(rig.controls.remembered)
        let remembered = try JSONDecoder().decode(ModelControls.Remembered.self, from: stored)

        let reopened = await makeRig(model: nil).controls
        reopened.seed(remembered)
        reopened.adopt(snapshot(running: true, model: "claude-opus-5"))
        #expect(reopened.model == "claude-sonnet-4-6")
        // With no turn running the pick has landed or never will: the snapshot is the truth.
        reopened.adopt(snapshot(running: false, model: "claude-opus-5"))
        #expect(reopened.model == "claude-opus-5")
    }

    @Test func theNextTurnNoteLeavesWhenTheTurnStarts() async {
        let rig = await makeRig()
        await pickMidTurn(sonnet, on: rig)
        #expect(rig.controls.message != nil)
        rig.controls.turnEnded()
        rig.controls.turnStarted()
        #expect(rig.controls.message == nil)
    }

    @Test func messagesLeaveByThemselvesAFailureLater() async {
        let rig = await makeRig()
        await pickMidTurn(sonnet, on: rig)
        #expect(await eventually { rig.sleeper.pendingCount == 1 })
        rig.sleeper.releaseAll()
        #expect(await eventually { rig.controls.message == nil })

        rig.gateway.update { $0.setModelResults = [.failure(GatewayError.notConnected)] }
        await rig.controls.pick(opus)
        rig.controls.turnStarted()
        #expect(rig.controls.message?.isInfo == false, "a failure is not cut short by a turn")
        #expect(await eventually { rig.sleeper.pendingCount == 1 })
        #expect(rig.sleeper.requestedDurations == [.seconds(4), .seconds(10)])
        rig.sleeper.releaseAll()
        #expect(await eventually { rig.controls.message == nil })
    }

    @Test func anOlderPicksFailureNeverUndoesANewerPick() async {
        let rig = await makeRig()
        let gate = AsyncGate()
        rig.gateway.update {
            $0.setModelGate = gate
            $0.setModelResults = [.failure(GatewayError.timeout(method: "config.set")), .success(.applied(model: nil, deferred: false))]
        }
        let first = Task { await rig.controls.pick(sonnet) }
        #expect(await eventually { rig.gateway.calls.filter { $0.hasPrefix("setModel") }.count == 1 })
        let second = Task { await rig.controls.pick(opus) }
        #expect(await eventually { rig.gateway.calls.filter { $0.hasPrefix("setModel") }.count == 2 })
        gate.open()
        await first.value
        await second.value
        #expect(rig.controls.model == "claude-opus-5")
        #expect(rig.controls.message == nil)
    }

    @Test func serverStateWaitsWhileAChangeIsInFlight() async {
        let rig = await makeRig()
        let gate = AsyncGate()
        rig.gateway.update { $0.setModelGate = gate }
        let task = Task { await rig.controls.pick(sonnet) }
        #expect(await eventually { rig.gateway.calls.contains { $0.hasPrefix("setModel") } })

        // A session.info that still describes the old model must not flip the pill back mid-switch.
        rig.controls.adopt(model: "claude-opus-5", provider: "anthropic", reasoningEffort: "high", fast: true)
        #expect(rig.controls.model == "claude-sonnet-4-6")
        #expect(rig.controls.reasoning == nil)

        gate.open()
        await task.value
        rig.controls.adopt(model: "claude-sonnet-4-6", provider: "anthropic", reasoningEffort: "high", fast: false)
        #expect(rig.controls.reasoning == .high)
    }

    // MARK: Chat without a session

    @Test func picksBeforeTheFirstMessageAreKeptForSessionCreate() async {
        let rig = await makeRig(runtime: nil)
        await rig.controls.pick(sonnet)
        await rig.controls.setReasoning(.high)
        await rig.controls.setFast(true)
        #expect(rig.gateway.calls.isEmpty, "no session to talk to yet")
        #expect(rig.controls.model == "claude-sonnet-4-6")
        #expect(rig.controls.overrides == SessionOverrides(model: sonnet, reasoning: .high, fast: true))
    }

    @Test func nothingPickedMeansNoOverrides() async {
        let rig = await makeRig(runtime: nil)
        #expect(rig.controls.overrides.isEmpty)
    }

    @Test func theCreatedSessionReplacesTheDraft() async {
        let rig = await makeRig(runtime: nil)
        await rig.controls.pick(sonnet)
        rig.controls.adopt(LiveSession(
            runtimeID: "rt", storedID: "st", running: false, model: "claude-sonnet-4-6", provider: "anthropic",
            reasoningEffort: "medium", fast: false
        ))
        #expect(rig.controls.overrides.isEmpty)
        #expect(rig.controls.reasoning == .medium)
        #expect(rig.controls.model == "claude-sonnet-4-6")
    }

    @Test func aStoredSessionIsResumedForAPickAndAResumeFailureRollsBack() async {
        let rig = await makeRig()
        rig.controls.resolveRuntime = { throw GatewayError.notConnected }
        await rig.controls.pick(sonnet)
        #expect(rig.controls.model == "claude-opus-5")
        #expect(rig.controls.message?.text == "Couldn't switch the model. Not connected to Hermes.")
    }

    // MARK: Reasoning and fast

    @Test func reasoningAppliesAtOnceAndRollsBackOnFailure() async {
        let rig = await makeRig()
        await rig.controls.setReasoning(.high)
        #expect(rig.controls.reasoning == .high)
        #expect(rig.gateway.calls == ["setReasoning(rt1,high)"])

        rig.gateway.update { $0.settingError = GatewayError.rpc(code: 4002, message: "bad level") }
        await rig.controls.setReasoning(.low)
        #expect(rig.controls.reasoning == .high)
        #expect(rig.controls.message?.text.contains("bad level") == true)
    }

    @Test func fastAppliesAtOnceAndRollsBackOnFailure() async {
        let rig = await makeRig()
        await rig.controls.setFast(true)
        #expect(rig.controls.fast)
        #expect(rig.controls.pillLabel == "Opus 5 · Fast")
        rig.gateway.update { $0.settingError = GatewayError.rpc(code: 4002, message: "fast mode is not available for this model") }
        await rig.controls.setFast(false)
        #expect(rig.controls.fast, "still fast after the refusal")
    }

    @Test func pillTextWritesTheNameAndEveryDetailWithoutSpacedDots() async throws {
        let rig = await makeRig()
        await rig.controls.setFast(true)
        let text = try #require(rig.controls.pillText)
        #expect(text.name == "Opus 5")
        #expect(text.details.first == "Fast", "the speed mode is kept")
        if rig.controls.supportsReasoning, rig.controls.isReasoningKnown {
            #expect(text.details.last == rig.controls.effectiveReasoning.shortLabel.lowercased(), "the reasoning level is kept")
        }
        #expect(text.detailLine?.contains(" ") == false, "the details are joined without spaces around the dot")
        #expect(rig.controls.pillLabel == "\(text.name) · \(text.details.first ?? "")")
    }

    // MARK: Capabilities

    @Test func capabilitiesDecideWhatTheControlsOffer() async {
        let rig = await makeRig()
        #expect(rig.controls.supportsReasoning)
        #expect(rig.controls.supportsFast)
        #expect(rig.controls.reasoningLevels == [.none, .minimal, .low, .medium, .high, .xhigh, .max])

        await rig.controls.pick(sonnet)
        #expect(rig.controls.supportsFast == false)
        // A fast flag left over from the previous model is not shown on one without fast mode.
        rig.controls.adopt(model: nil, provider: nil, reasoningEffort: nil, fast: true)
        #expect(rig.controls.pillLabel == "Sonnet 4.6")
    }

    @Test func aModelThatMustThinkOffersNoOffLevel() async {
        let dashboard = FakeDashboard()
        dashboard.update {
            $0.modelOptionsResult = .success(ModelOptions(providers: [ModelProviderOption(
                slug: "p", models: ["m"], capabilities: ["m": ModelCapabilities(reasoning: true, canDisableReasoning: false)]
            )]))
        }
        let catalog = ModelCatalog(dashboard: dashboard)
        await catalog.load(profile: nil)
        let controls = ModelControls(catalog: catalog, filter: .ephemeral(), profile: nil, gateway: FakeGateway(), model: "m")
        controls.adopt(model: "m", provider: "p", reasoningEffort: "ultra", fast: nil)
        #expect(controls.reasoningLevels == [.minimal, .low, .medium, .high, .xhigh, .max, .ultra], "ultra shows while it is current")
    }

    @Test func withoutACatalogTheReasoningPillFollowsTheSessionReport() async {
        let rig = await makeRig(loadCatalog: false)
        #expect(!rig.controls.supportsReasoning)
        rig.controls.adopt(model: nil, provider: nil, reasoningEffort: "medium", fast: nil)
        #expect(rig.controls.supportsReasoning)
        #expect(rig.controls.effectiveReasoning == .medium)
    }

    @Test func anEmptyReasoningReportMeansTheProviderDefault() async {
        let rig = await makeRig()
        rig.controls.adopt(model: nil, provider: nil, reasoningEffort: "high", fast: nil)
        #expect(rig.controls.reasoning == .high)
        rig.controls.adopt(model: nil, provider: nil, reasoningEffort: "", fast: nil)
        #expect(rig.controls.reasoning == nil)
        #expect(rig.controls.effectiveReasoning == .medium)
    }

    @Test func aDifferentModelInvalidatesTheKnownProvider() async {
        let rig = await makeRig()
        rig.controls.adopt(model: "nous/welcome", provider: nil, reasoningEffort: nil, fast: nil)
        #expect(rig.controls.provider == nil)
        #expect(rig.controls.model == "nous/welcome")
    }
}
