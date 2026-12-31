import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// That the view model hands `SendRules` the right facts and carries the answer out. The rules themselves are tested in
/// HermesChat (`SendRulesTests`).
@MainActor
@Suite("Chat send wiring")
struct ChatSendWiringTests {
    private func harness(running: Bool = false) async -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = running }
        }
        await harness.start()
        return harness
    }

    private func sends(_ h: ChatHarness) -> [String] {
        h.gateway.calls.filter { $0.hasPrefix("submit(") || $0.hasPrefix("steer(") }
    }

    private func approval() -> ServerRequest {
        .approval(ApprovalRequest(
            id: "a1", sessionID: "rt-s1", command: "ls", description: "d", choices: [.once, .deny], toolName: nil
        ))
    }

    @Test("typed text answers the one open question instead of going out as a message")
    func typedAnswer() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.gateway.request(.clarify(ClarifyRequest(
            id: "c1", sessionID: "rt-s1",
            questions: [ClarifyQuestion(id: "q1", question: "Which?", choices: ["a", "b"], multiSelect: false)]
        )))
        #expect(await eventually { h.model.transcript.pendingRequests.count == 1 })
        h.model.composer.draft = "neither"
        h.model.send()
        #expect(await eventually { h.model.transcript.pendingRequests.isEmpty })
        #expect(sends(h).isEmpty && h.model.controls.queue.isEmpty)
    }

    @Test("a turn that waits on an approval queues the message instead of steering it")
    func blockedTurnQueues() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.gateway.request(approval())
        #expect(await eventually { !h.model.transcript.pendingRequests.isEmpty })
        h.model.composer.draft = "after"
        h.model.send()
        #expect(h.model.controls.queue.map(\.text) == ["after"])
        #expect(sends(h).isEmpty)
    }

    @Test("an open approval holds the queue, also with no turn running")
    func openRequestHoldsTheQueue() async {
        let h = await harness()
        defer { h.stop() }
        h.gateway.request(approval())
        #expect(await eventually { !h.model.transcript.pendingRequests.isEmpty })
        h.model.controls.enqueue(QueuedMessage(text: "held", attachments: []))
        h.model.drainQueueIfIdle()
        #expect(h.model.controls.queue.count == 1)
    }

    @Test("the queue waits for a delivery in flight, also when its row is no longer unsettled")
    func deliveryInFlightHoldsTheQueue() async {
        let h = await harness()
        defer { h.stop() }
        let gate = AsyncGate()
        h.gateway.update { $0.submitGate = gate }
        h.model.composer.draft = "first"
        h.model.send()
        #expect(await h.waitForCall("submit(rt-s1,first)"))
        // As a reconnect does when the stored rows already hold the message: the answer is still to come.
        h.model.updateTranscript {
            $0.updateDelivery(of: $0.lastUser?.id ?? "", to: .sent)
            $0.setRunning(false, at: Date())
        }
        h.model.controls.enqueue(QueuedMessage(text: "second", attachments: []))
        h.model.drainQueueIfIdle()
        #expect(h.model.controls.queue.count == 1)
        gate.open()
    }

    @Test("after Stop the queue waits; a typed message continues it behind itself")
    func stopThenSend() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "later"
        h.model.queueDraft()
        h.model.stop()
        h.emit(.messageComplete(MessageCompletion(text: "", status: .interrupted)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
        #expect(sends(h).isEmpty && h.model.controls.queue.count == 1)

        h.model.composer.draft = "now"
        h.model.send()
        #expect(await h.waitForCall("submit(rt-s1,now)"))
        h.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        h.emit(.messageComplete(MessageCompletion(text: "ok", status: .complete)), runtimeID: "rt-s1")
        #expect(await h.waitForCall("submit(rt-s1,later)"))
    }

    @Test("Send now leaves a queued picture queued while the turn runs")
    func sendNowKeepsAttachments() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "look"
        h.model.composer.add(Fixture.image())
        h.model.queueDraft()
        h.model.sendQueuedNow(h.model.controls.queue[0].id)
        #expect(h.model.controls.queue.count == 1)
        #expect(sends(h).isEmpty)
    }

    @Test("closing the screen puts the queued messages back into the draft")
    func closingRestoresTheQueue() async {
        let h = await harness(running: true)
        h.model.composer.draft = "held"
        h.model.queueDraft()
        h.stop()
        #expect(await eventually { h.model.composer.draft == "held" && h.model.controls.queue.isEmpty })
    }

    @Test("a turn that ran and ended before the submit was answered is not marked as running again")
    func lateReceipt() async {
        let h = await harness()
        defer { h.stop() }
        let gate = AsyncGate()
        h.gateway.update { $0.submitGate = gate }
        h.model.composer.draft = "quick"
        h.model.send()
        #expect(await h.waitForCall("submit(rt-s1,quick)"))
        let events = h.model.eventCount
        h.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        h.emit(.messageComplete(MessageCompletion(text: "ok", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { h.model.eventCount == events + 2 && !h.model.isRunning })
        gate.open()
        #expect(await eventually { h.model.transcript.lastUser?.delivery == .sent })
        #expect(!h.model.isRunning)
    }

    @Test("a rewind is not parked for the connection")
    func rewindIsNotHeld() async {
        let h = await harness()
        defer { h.stop() }
        h.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        #expect(await eventually { h.model.holdsSendsBack })
        h.model.performRewind(
            RewindRequest(kind: .regenerate, itemID: "row-1", rowID: 1, text: "List two fruits", keptAttachments: []),
            confirmedDeep: false
        )
        #expect(h.model.transcript.lastUser?.delivery != .waiting)
        #expect(h.model.outbox.isEmpty)
    }

    @Test("Retry does nothing for a message that did not fail")
    func retryOnlyFailed() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "mid-turn"
        h.model.send()
        #expect(await eventually { h.model.transcript.lastUser?.delivery == .steering })
        h.model.retry(messageID: h.model.transcript.lastUser?.id ?? "")
        #expect(h.model.transcript.lastUser?.delivery == .steering)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(sends(h).count == 1)
    }

    @Test("a message with a picture is sent again without looking for its text among the stored rows")
    func picturesAreNotLookedUp() async {
        let h = await harness()
        defer { h.stop() }
        h.gateway.update { $0.submitResult = .failure(GatewayError.timeout(method: "prompt.submit")) }
        h.model.composer.draft = "look"
        h.model.composer.add(Fixture.image())
        h.model.send()
        #expect(await eventually { if case .failed? = h.model.transcript.lastUser?.delivery { true } else { false } })
        h.dashboard.update {
            $0.recentMessagesResult = .success(Fixture.history() + [RawMessage(rowID: 7, role: .user, content: "look", timestamp: Date())])
        }
        h.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 9)) }
        h.model.retry(messageID: h.model.transcript.lastUser?.id ?? "")
        #expect(await eventually { sends(h).count == 2 })
    }
}
