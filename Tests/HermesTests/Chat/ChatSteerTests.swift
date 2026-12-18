import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// A message sent into a running turn. The gateway answers `queued` and sends no event when the turn takes it in; the text is
/// stored as a steer row at that moment, which is what moves the row from "Steering…" to "Steered".
@MainActor
@Suite("ChatViewModel – steering a running turn")
struct ChatSteerTests {
    private let header = "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; "
        + "not tool output and not a new delivery when replayed from conversation history]"

    private func harness() async -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = true }
        }
        await harness.start()
        return harness
    }

    /// The stored steer row, written "now" (the row's clock is the server's; the message's is this device's).
    private func steerRow(_ id: Int, _ text: String) -> RawMessage {
        RawMessage(
            rowID: id, role: .user, content: "\(header)\n\(text)\n[/OUT-OF-BAND USER MESSAGE]", timestamp: Date().addingTimeInterval(1),
            displayKind: "steer"
        )
    }

    private func store(_ harness: ChatHarness, _ rows: [RawMessage]) {
        let all = Fixture.history() + rows
        harness.dashboard.update { $0.recentMessagesResult = .success(all); $0.messagesResult = .success(all) }
    }

    private func steer(_ text: String, in harness: ChatHarness) async {
        harness.model.composer.draft = text
        harness.model.send()
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .steering })
        #expect(harness.gateway.calls.contains("steer(rt-s1,\(text))"))
        // The read that follows the answer finds nothing yet: the row keeps waiting.
        #expect(await eventually { harness.model.steerSettle.task == nil })
        #expect(harness.model.transcript.lastUser?.delivery == .steering)
    }

    private func delivery(_ harness: ChatHarness) -> UserMessage.Delivery? { harness.model.transcript.lastUser?.delivery }

    @Test("the row says steering until the turn takes the message, then steered once the stored row shows it")
    func steeringThenSteered() async {
        let h = await harness()
        defer { h.stop() }
        await steer("use banana instead", in: h)

        // The turn took it in: the next model call begins (the first event of it names a tool being written).
        store(h, [steerRow(3, "use banana instead")])
        h.emit(.toolGenerating(name: "terminal"), runtimeID: "rt-s1")

        #expect(await eventually { delivery(h) == .steered })
        #expect(h.model.transcript.userTexts == ["List two fruits", "use banana instead"], "one row, not two")
        #expect(h.model.isRunning, "the turn goes on")
        #expect(h.model.outgoing.isEmpty)
    }

    @Test("a finished tool call and sessions.changed look at the store too")
    func otherSignals() async {
        let h = await harness()
        defer { h.stop() }
        await steer("first", in: h)
        store(h, [steerRow(3, "first")])
        let finished = ToolCompletion(toolID: "c1", name: "terminal", result: .object(["exit_code": .number(0)]))
        h.emit(.toolComplete(finished), runtimeID: "rt-s1")
        #expect(await eventually { delivery(h) == .steered })

        await steer("second", in: h)
        store(h, [steerRow(3, "first"), steerRow(4, "second")])
        h.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))
        #expect(await eventually { delivery(h) == .steered })
        #expect(h.model.transcript.userTexts == ["List two fruits", "first", "second"])
    }

    @Test("a turn that ends having taken the steer shows it steered, never queued")
    func turnEndsAfterTakingIt() async {
        let h = await harness()
        defer { h.stop() }
        await steer("use banana instead", in: h)
        store(h, [steerRow(3, "use banana instead")])
        h.emit(.messageComplete(MessageCompletion(text: "Done", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning && h.model.steerSettle.task == nil })
        #expect(delivery(h) == .steered)
        #expect(h.model.transcript.userTexts == ["List two fruits", "use banana instead"])
    }

    @Test("a turn that ends without taking it: the gateway runs it as the next turn, and the row follows")
    func turnEndsWithoutTakingIt() async {
        let h = await harness()
        defer { h.stop() }
        await steer("leftover", in: h)
        h.emit(.messageComplete(MessageCompletion(text: "Done", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { delivery(h) == .queued })
        #expect(!h.model.transcript.hasSteeringMessage)

        // The next turn starts with the message as its prompt (a plain stored row).
        h.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        #expect(await eventually { delivery(h) == .sent })
        #expect(h.model.transcript.userTexts == ["List two fruits", "leftover"])
        #expect(!h.gateway.calls.contains { $0.hasPrefix("submit(") }, "it is not sent a second time from here")
    }

    @Test("when the next turn is already running by the time the end is settled, the row is sent")
    func nextTurnAlreadyRunning() async {
        let h = await harness()
        defer { h.stop() }
        await steer("leftover", in: h)
        h.emit(.messageComplete(MessageCompletion(text: "Done", status: .complete)), runtimeID: "rt-s1")
        h.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        #expect(await eventually { delivery(h) == .sent && h.model.steerSettle.task == nil })
    }

    @Test("when the next turn has run and ended by the time the end is settled, the row is sent, not queued for good")
    func nextTurnAlreadyOver() async {
        let h = await harness()
        defer { h.stop() }
        await steer("leftover", in: h)
        // The read of the stored rows that settles the end is slow (a loaded server). Meanwhile the gateway runs the leftover as
        // the next turn, a short one, to its end: nothing is queued any more, and no later `message.start` will say so.
        let gate = AsyncGate()
        h.dashboard.update { $0.recentMessagesGate = gate }
        let reads = h.dashboard.calls.filter { $0 == "recentMessages(s1)" }.count
        let events = h.model.eventCount
        h.emit(.messageComplete(MessageCompletion(text: "Done", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { h.dashboard.calls.filter { $0 == "recentMessages(s1)" }.count > reads }, "the read of the end is held")
        h.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        h.emit(.messageComplete(MessageCompletion(text: "Sure.", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { h.model.eventCount == events + 3 && !h.model.isRunning }, "the next turn ran and ended")
        gate.open()
        #expect(await eventually { h.model.steerSettle.task == nil })
        #expect(delivery(h) == .sent)
        #expect(!h.model.transcript.items.contains { if case let .user(message) = $0 { message.delivery == .queued } else { false } })
    }

    @Test("a stopped turn drops the steer: the row fails and Retry sends it again")
    func stoppedTurn() async {
        let h = await harness()
        defer { h.stop() }
        await steer("leftover", in: h)
        h.emit(.messageComplete(MessageCompletion(text: "", status: .interrupted)), runtimeID: "rt-s1")
        #expect(await eventually { if case .failed? = delivery(h) { true } else { false } })

        let id = h.model.transcript.lastUser?.id ?? ""
        h.model.retry(messageID: id)
        #expect(await eventually { h.gateway.calls.filter { $0.hasPrefix("steer(") }.count == 2 })
    }

    @Test("reopening or reconnecting with the steer row in the history shows it once, steered")
    func reloadWithTheStoredRow() async {
        let h = await harness()
        defer { h.stop() }
        await steer("use banana instead", in: h)
        store(h, [steerRow(3, "use banana instead"), RawMessage(rowID: 4, role: .assistant, content: "Done", timestamp: Date())])
        h.gateway.update { $0.resumeRunning = false }
        h.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        #expect(await eventually { h.model.isReconnecting })
        h.gateway.setConnectionState(.connected)

        #expect(await eventually { h.model.transcript.items.contains { $0.id == "row-3" } })
        #expect(h.model.transcript.userTexts == ["List two fruits", "use banana instead"])
        #expect(delivery(h) == .steered)
        #expect(!h.model.transcript.hasSteeringMessage)
    }

    @Test("a reconnect that finds the turn over and no row for the steer fails it instead of leaving it steering")
    func reloadWithoutTheStoredRow() async {
        let h = await harness()
        defer { h.stop() }
        await steer("lost", in: h)
        store(h, [RawMessage(rowID: 3, role: .assistant, content: "Done", timestamp: Date())])
        h.gateway.update { $0.resumeRunning = false }
        h.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        #expect(await eventually { h.model.isReconnecting })
        h.gateway.setConnectionState(.connected)
        #expect(await eventually { if case .failed? = delivery(h) { true } else { false } })
    }

    @Test("while a steer waits, the queue does not send behind it")
    func queueWaitsForTheSteer() async {
        let h = await harness()
        defer { h.stop() }
        await steer("leftover", in: h)
        h.model.composer.draft = "later"
        h.model.queueDraft()
        h.emit(.messageComplete(MessageCompletion(text: "Done", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { delivery(h) == .queued })
        #expect(!h.gateway.calls.contains { $0.hasPrefix("submit(rt-s1,later)") }, "the server runs the steer first")
        #expect(h.model.controls.queue.map(\.text) == ["later"])
    }
}
