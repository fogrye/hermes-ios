import Foundation
import HermesCore
import Testing

@testable import HermesChat

@Suite("ChatTranscript – messages that wait for the connection")
struct ChatTranscriptWaitingTests {
    private let now = Date(timeIntervalSince1970: 4_000_000)

    private func history(_ texts: String...) -> [RawMessage] {
        texts.enumerated().map { index, text in
            RawMessage(rowID: index + 1, role: .user, content: text, timestamp: now.addingTimeInterval(Double(index)))
        }
    }

    @Test("a waiting message stays at the end of a replaced history, even when a stored row says the same")
    func staysThroughReplaceHistory() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "ok", attachments: [], at: now, delivery: .waiting)
        transcript.appendLocalUserMessage(id: "local-2", text: "failed one", attachments: [], at: now, delivery: .sending)
        transcript.replaceHistory(history("hello", "ok"))
        // The stored "ok" is somebody's earlier message: nothing of the server's can be the one that never left.
        #expect(transcript.items.map(\.id) == ["row-1", "row-2", "local-1", "local-2"])
        guard case let .user(waiting) = transcript.items[2] else {
            Issue.record("a user row was expected")
            return
        }
        #expect(waiting.delivery == .waiting)
    }

    @Test("a sending message that the history already holds is dropped, as before")
    func sendingIsStillMatched() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "ok", attachments: [], at: now)
        transcript.replaceHistory(history("hello", "ok"))
        #expect(transcript.items.map(\.id) == ["row-1", "row-2"])
    }

    @Test("waiting is a local state: it is never stored, never a turn")
    func localState() {
        #expect(!UserMessage.Delivery.waiting.isStored)
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "ok", attachments: [], at: now, delivery: .waiting)
        #expect(!transcript.isRunning)
        transcript.updateDelivery(of: "local-1", to: .sending)
        guard case let .user(message) = transcript.items[0] else {
            Issue.record("a user row was expected")
            return
        }
        #expect(message.delivery == .sending)
    }

    @Test("a released message is sending from the moment it leaves, and the turn's clock starts then, not when it was typed")
    func releaseRestamps() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "ok", attachments: [], at: now, delivery: .waiting)
        let left = now.addingTimeInterval(9)
        transcript.updateDelivery(of: "local-1", to: .sending, restampedAt: left)
        transcript.setRunning(true, at: left)
        guard case let .user(message) = transcript.items[0] else {
            Issue.record("a user row was expected")
            return
        }
        #expect(message.delivery == .sending)
        #expect(message.timestamp == left)
        #expect(transcript.turnStartedAt == left)
    }
}
