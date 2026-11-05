import Foundation
import HermesChat
import HermesCore
import SwiftUI
import Testing
@testable import Hermes

/// The follow-the-end rule, sends racing an attach, drafts that must survive a failed send, and withdrawals while held.
@MainActor
@Suite("Chat follow rule, racing sends and drafts")
struct ChatFollowAndSendTests {
    // MARK: Follow rule

    @Test("only the user's drag or fling changes whether the end is followed")
    func followRule() {
        // Dragging: leaving the end by more than a point stops following at once…
        #expect(ChatFollowRule.isFollowing(phase: .interacting, distance: 0, current: true))
        #expect(!ChatFollowRule.isFollowing(phase: .interacting, distance: 5, current: true))
        #expect(!ChatFollowRule.isFollowing(phase: .decelerating, distance: 5, current: true))
        // …and coming back within the tolerance starts following again.
        #expect(ChatFollowRule.isFollowing(phase: .interacting, distance: 20, current: false))
        #expect(ChatFollowRule.isFollowing(phase: .decelerating, distance: ChatFollowRule.tolerance, current: false))
        #expect(!ChatFollowRule.isFollowing(phase: .interacting, distance: 40, current: false))
        // A programmatic (animated) scroll, a resting finger and layout changes never change it.
        for phase in [ScrollPhase.animating, .idle, .tracking] {
            #expect(ChatFollowRule.isFollowing(phase: phase, distance: 500, current: true))
            #expect(!ChatFollowRule.isFollowing(phase: phase, distance: 0, current: false))
        }
    }

    @Test("the view re-pins only while following, at rest, and short of the end")
    func repinRule() {
        #expect(ChatFollowRule.shouldRepin(phase: .idle, isFollowing: true, distance: 34))
        #expect(!ChatFollowRule.shouldRepin(phase: .idle, isFollowing: true, distance: 0.2), "already at the end")
        #expect(!ChatFollowRule.shouldRepin(phase: .idle, isFollowing: false, distance: 34))
        for phase in [ScrollPhase.tracking, .interacting, .decelerating, .animating] {
            #expect(!ChatFollowRule.shouldRepin(phase: phase, isFollowing: true, distance: 34), "never fight a drag or an animation")
        }
    }

    // MARK: Sends racing the attach

    private func gatedHistory(
        history: [RawMessage], receiptRow: Int?
    ) -> (harness: ChatHarness, messages: AsyncGate) {
        let gate = AsyncGate()
        let harness = ChatHarness(target: .session(Fixture.summary()), history: history) { dashboard, gateway in
            dashboard.update { $0.messagesGate = gate }
            gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: receiptRow)) }
        }
        return (harness, gate)
    }

    @Test("an image-only send is not duplicated when the history already holds it under Desktop's default prompt")
    func imageOnlySendIsNotDuplicated() async {
        let stored = RawMessage(
            rowID: 3, role: .user, content: ChatViewModel.imageOnlyPrompt, timestamp: Date(timeIntervalSince1970: 3)
        )
        let (harness, messages) = gatedHistory(history: Fixture.history() + [stored], receiptRow: 3)
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { messages.waiterCount == 1 })

        harness.model.composer.add(Fixture.image())
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        messages.open()
        #expect(await eventually { harness.model.phase == .ready })

        let users = harness.model.transcript.items.filter { if case .user = $0 { true } else { false } }
        #expect(users.count == 2, "the stored row replaces the local bubble")
        #expect(harness.model.transcript.userTexts == ["List two fruits", ChatViewModel.imageOnlyPrompt])
    }

    @Test("a repeated message is matched by its server row, so the new bubble survives an older identical one")
    func repeatedTextKeepsTheNewBubble() async {
        let (harness, messages) = gatedHistory(history: Fixture.history(), receiptRow: 7)
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { messages.waiterCount == 1 })

        harness.model.composer.draft = "List two fruits"
        harness.model.send()
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        messages.open()
        #expect(await eventually { harness.model.phase == .ready })

        #expect(harness.model.transcript.userTexts == ["List two fruits", "List two fruits"])
    }

    // MARK: Attach failures of a chat created here

    @Test("a reattach that fails in a chat created in the app says so instead of failing silently")
    func createdChatReattachFailureToasts() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }
        harness.model.composer.draft = "hi"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))

        harness.gateway.update { $0.resumeError = GatewayError.timeout(method: "session.resume") }
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.errorMessage == "Hermes didn't respond in time." })
        #expect(harness.model.phase == .ready)
    }

    // MARK: Withdrawals while held

    @Test("approval.cancelled with no ids withdraws held approvals of its own session only")
    func heldWithdrawalIsScopedToItsSession() async {
        let gate = AsyncGate()
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeGate = gate }
        }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { gate.waiterCount == 1 })
        harness.gateway.request(.approval(Fixture.approval(id: "srq-mine", session: "rt-s1")))
        #expect(await eventually { harness.model.heldRequests.count == 1 })

        harness.emit(.approvalCancelled(requestIDs: []), runtimeID: "rt-other")
        #expect(await eventually { harness.model.heldRequests.count == 1 }, "another session's withdrawal leaves it")

        harness.emit(.approvalCancelled(requestIDs: []), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.heldRequests.isEmpty })
        gate.open()
        #expect(await eventually { harness.model.phase == .ready })
        #expect(harness.model.transcript.pendingRequests.isEmpty)
    }

    // MARK: Drafts

    @Test("a send that fails after the screen is gone keeps its text next to whatever was typed since")
    func failedSendKeepsTheTextInTheStore() async {
        let drafts = ChatDraftStore()
        let gate = AsyncGate()
        let harness = ChatHarness(
            target: .session(Fixture.summary()), history: Fixture.history(), drafts: drafts
        ) { _, gateway in
            gateway.update {
                $0.resumeGate = gate
                $0.submitResult = .failure(GatewayError.notConnected)
            }
        }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { gate.waiterCount == 1 })

        harness.model.composer.draft = "first words"
        harness.model.send()
        // The chat was left and opened again: the store holds what was typed since.
        drafts.save("typed afterwards", for: "session:s1")
        gate.open()

        #expect(await eventually { drafts.draft(for: "session:s1") == "first words\ntyped afterwards" })
    }

    @Test("a failed send with nothing stored simply saves the restored text")
    func failedSendSavesTheRestoredText() async {
        let drafts = ChatDraftStore()
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), drafts: drafts) { _, gateway in
            gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        }
        await harness.start()
        defer { harness.stop() }
        harness.model.composer.draft = "keep me"
        harness.model.send()
        #expect(await eventually { drafts.draft(for: "session:s1") == "keep me" })
    }

    @Test("bot chats keep their drafts under the bot's name")
    func botDraftsPersist() async {
        let drafts = ChatDraftStore()
        let first = ChatHarness(target: .bot(Fixture.bot(name: "writer")), drafts: drafts)
        await first.start()
        first.model.composer.draft = "outline please"
        first.model.saveDraft()
        first.stop()
        #expect(ChatHarness(target: .bot(Fixture.bot(name: "writer")), drafts: drafts).model.composer.draft == "outline please")
        #expect(ChatHarness(target: .bot(Fixture.bot(name: "other")), drafts: drafts).model.composer.draft.isEmpty)
    }

    // MARK: Copy

    @Test("Copy result uses the whole result, not the clipped display text")
    func copyUsesTheFullResult() {
        let huge = JSONValue.string(String(repeating: "x", count: 20_000))
        #expect(ChatFormat.fullPayload(huge)?.count == 20_000)
        #expect(ChatFormat.payload(huge)?.hasSuffix("more characters)") == true)
        #expect(ChatFormat.fullPayload(.null) == nil)
    }
}
