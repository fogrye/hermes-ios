import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// The chat view model's side of model selection: picks on a live chat, picks before the first message, and what
/// the server reports back.
@MainActor
struct ChatModelSelectionTests {
    private let sonnet = ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6")

    @Test func theChatsPickReachesTheGatewayAndTheHeaderFollows() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()

        await harness.model.modelControls.pick(sonnet)

        #expect(harness.gateway.calls.contains("setModel(rt-s1,anthropic,claude-sonnet-4-6,false)"))
        #expect(harness.model.modelSubtitle == "Sonnet 4.6")
        #expect(harness.model.composer.modelControls === harness.model.modelControls)
    }

    @Test func aPickBeforeTheFirstMessageRidesOnSessionCreate() async {
        let harness = ChatHarness(target: .newChat(profile: "work"))
        await harness.start()

        await harness.model.modelControls.pick(sonnet)
        await harness.model.modelControls.setReasoning(.high)
        #expect(harness.gateway.calls.allSatisfy { !$0.hasPrefix("setModel") && !$0.hasPrefix("setReasoning") })
        #expect(harness.model.modelSubtitle == "Sonnet 4.6")

        harness.model.composer.draft = "hello"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))

        let overrides = harness.gateway.state.withLock { $0.createOverrides }
        #expect(overrides == [SessionOverrides(model: sonnet, reasoning: .high)])
        // The created session's own report now owns the state; the draft is spent.
        #expect(harness.model.modelControls.overrides.isEmpty)
        #expect(harness.model.modelControls.reasoning == .high)
        #expect(harness.model.modelSubtitle == "Sonnet 4.6")
    }

    @Test func aNewChatWithoutPicksCreatesWithTheProfileDefaults() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        harness.model.composer.draft = "hello"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(harness.gateway.state.withLock { $0.createOverrides } == [SessionOverrides.none])
    }

    @Test func aBotChatCreatesItsHiddenSessionWithThePick() async {
        let harness = ChatHarness(target: .bot(Fixture.bot()))
        await harness.start()
        await harness.model.modelControls.pick(sonnet)
        harness.model.composer.draft = "hello"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(harness.gateway.calls.contains("create(researcher,Bot Chat,true)"))
        #expect(harness.gateway.state.withLock { $0.createOverrides } == [SessionOverrides(model: sonnet)])
    }

    @Test func sessionInfoUpdatesModelReasoningAndSpeed() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()

        harness.emit(
            .sessionInfo(model: "claude-opus-5", provider: "anthropic", running: false, reasoningEffort: "xhigh", fast: true),
            runtimeID: "rt-s1"
        )
        #expect(await eventually { harness.model.modelControls.reasoning == .xhigh })
        #expect(harness.model.modelControls.fast)
        #expect(harness.model.modelControls.model == "claude-opus-5")
        #expect(harness.model.modelSubtitle == "Opus 5")
    }

    @Test func theResumedSessionReportsItsReasoningAndSpeed() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), configure: { _, gateway in
            gateway.update { $0.resumeProvider = "nous"; $0.resumeReasoning = "low"; $0.resumeFast = true }
        })
        await harness.start()
        #expect(harness.model.modelControls.reasoning == .low)
        #expect(harness.model.modelControls.fast)
        #expect(harness.model.modelControls.provider == "nous")
    }

    @Test func aPickWhileTheChatIsStillAttachingResumesTheSession() async {
        let gate = AsyncGate()
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), configure: { _, gateway in
            gateway.update { $0.resumeGate = gate }
        })
        harness.begin()
        #expect(await eventually { harness.gateway.calls.contains("resume(s1)") })

        let pick = Task { await harness.model.modelControls.pick(sonnet) }
        await Task.yield()
        #expect(harness.gateway.calls.filter { $0.hasPrefix("resume") }.count == 1, "the attach's resume is shared")
        gate.open()
        await pick.value
        #expect(harness.gateway.calls.contains("setModel(rt-s1,anthropic,claude-sonnet-4-6,false)"))
        harness.stop()
    }
}
