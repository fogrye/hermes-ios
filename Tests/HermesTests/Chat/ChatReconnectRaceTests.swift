import Foundation
import HermesChat
import HermesCore
import Testing

@testable import Hermes

/// A message that goes out while the history of a (re)attach is being read: the turn it starts can run and finish inside
/// that read. What the chat shows afterwards must be the finished turn, not a turn that is "still running" for good.
@MainActor
@Suite("Chat reconnect race")
struct ChatReconnectRaceTests {
    private let now = Date()

    private func finishedTurn(_ text: String, rows first: Int) -> [RawMessage] {
        [
            RawMessage(rowID: first, role: .user, content: text, timestamp: now),
            RawMessage(rowID: first + 1, role: .assistant, content: "done", timestamp: now.addingTimeInterval(1)),
        ]
    }

    private func raceHarness(_ messages: AsyncGate, stored: [RawMessage], receiptRow: Int) -> ChatHarness {
        ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { dashboard, gateway in
            dashboard.update {
                $0.messagesGate = messages
                $0.messagesResult = .success(Fixture.history() + stored)
            }
            gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: receiptRow)) }
        }
    }

    @Test("a turn that started and finished inside the history read leaves the chat idle")
    func fastTurnInsideTheHistoryRead() async {
        let messages = AsyncGate()
        let harness = raceHarness(messages, stored: finishedTurn("quick", rows: 3), receiptRow: 3)
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { messages.waiterCount == 1 })

        harness.model.composer.draft = "quick"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(await eventually { harness.model.lastUserDelivery == .sent })

        // The whole turn happens while the read is in flight: its events are held, and the stored rows the read returns
        // already hold the finished reply.
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "done", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        harness.emit(
            .messageComplete(MessageCompletion(text: "done", status: .complete, finalAssistantRowID: 4)), runtimeID: "rt-s1"
        )
        #expect(await eventually { harness.model.attachBuffer.events.count == 3 })

        messages.open()
        #expect(await eventually { harness.model.phase == .ready && harness.model.attachBuffer.events.isEmpty })
        #expect(harness.model.transcript.assistantTexts == ["Apple and pear.", "done"])
        #expect(!harness.model.isRunning, "the turn is over: no Stop, no \"Working\"")
        #expect(harness.model.composer.primaryAction != .stop)
    }

    @Test("a turn that is still running when the history is read keeps the chat running")
    func slowTurnIsStillRunning() async {
        let messages = AsyncGate()
        // The stored rows hold the message and no reply yet.
        let stored = [RawMessage(rowID: 3, role: .user, content: "slow", timestamp: now)]
        let harness = raceHarness(messages, stored: stored, receiptRow: 3)
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { messages.waiterCount == 1 })

        harness.model.composer.draft = "slow"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(await eventually { harness.model.lastUserDelivery == .sent })

        messages.open()
        #expect(await eventually { harness.model.phase == .ready })
        #expect(harness.model.isRunning, "the reply has not been stored yet: the turn is still going")
    }
}
