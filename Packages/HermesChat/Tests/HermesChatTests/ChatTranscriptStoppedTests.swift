import Foundation
import HermesCore
import Testing
@testable import HermesChat

/// A turn the user stopped: the mark goes on its reply (`AssistantMessage.isStopped`), never on an item of its own, so it can
/// neither float between two messages nor appear twice, and the stored history says the same.
@Suite("ChatTranscript – a stopped reply")
struct ChatTranscriptStoppedTests {
    private let base = Date(timeIntervalSince1970: 3_000_000)

    private func run(
        _ kinds: [GatewayEvent.Kind], from transcript: ChatTranscript = ChatTranscript(), seq: Int = 1, at start: TimeInterval = 0
    ) -> ChatTranscript {
        var transcript = transcript
        for (offset, kind) in kinds.enumerated() {
            let at = base.addingTimeInterval(start + Double(offset))
            transcript.apply(GatewayEvent(sessionID: "s", seq: seq + offset, kind: kind), at: at)
        }
        return transcript
    }

    private func delta(_ text: String) -> GatewayEvent.Kind {
        .messageDelta(text: text, segment: 0, turnID: "t")
    }

    private func complete(_ text: String, status: MessageCompletion.Status = .complete) -> GatewayEvent.Kind {
        .messageComplete(MessageCompletion(text: text, status: status))
    }

    /// The reply of a stopped turn, as the reducer shows it.
    private func stoppedFlags(_ transcript: ChatTranscript) -> [Bool] {
        transcript.items.compactMap { item in if case let .assistant(message) = item { message.isStopped } else { nil } }
    }

    @Test("a stopped turn marks its own reply, in place: the mark is no item that could float or repeat")
    func stoppedReplyIsMarked() {
        let transcript = run([.messageStart(turnID: "t"), delta("Once upon"), complete("Once upon a", status: .interrupted)])
        #expect(transcript.items.map(\.kindName) == ["assistant"])
        guard case let .assistant(reply) = transcript.items[0] else { return fail("assistant expected") }
        #expect(reply.text == "Once upon a")
        #expect(reply.isStopped)
        #expect(!reply.isStreaming)
    }

    @Test("a turn stopped before it wrote anything marks nothing, and never the reply of an earlier turn")
    func stoppedWithoutReplyMarksNothing() {
        var transcript = ChatTranscript()
        transcript.replaceHistory([
            RawMessage(rowID: 1, role: .user, content: "hi", timestamp: base),
            RawMessage(rowID: 2, role: .assistant, content: "hello", timestamp: base),
            RawMessage(rowID: 3, role: .user, content: "again", timestamp: base),
        ])
        let tool = GatewayEvent.Kind.toolStart(ToolStart(toolID: "a", name: "terminal", context: nil, args: .object([:])))
        transcript = run([.messageStart(turnID: "t2"), tool, complete("", status: .interrupted)], from: transcript)
        #expect(stoppedFlags(transcript) == [false])
        #expect(transcript.items.map(\.kindName) == ["user", "assistant", "user", "tool"])
    }

    @Test("the mark stays on its reply after the next message, and the next reply is not stopped")
    func stoppedMarkStaysUnderItsReply() {
        var transcript = run([.messageStart(turnID: "t1"), delta("Once upon"), complete("Once upon", status: .interrupted)])
        transcript.appendLocalUserMessage(id: "local-1", text: "next", attachments: [], at: base.addingTimeInterval(10))
        transcript = run([.messageStart(turnID: "t2"), delta("Sure."), complete("Sure.")], from: transcript, seq: 10, at: 11)
        #expect(transcript.items.map(\.kindName) == ["assistant", "user", "assistant"])
        #expect(stoppedFlags(transcript) == [true, false])
    }

    @Test("a message queued behind the running turn does not hide the reply the stop belongs to")
    func queuedMessageDoesNotHideTheStoppedReply() {
        var transcript = run([.messageStart(turnID: "t1"), delta("Once")])
        transcript.appendLocalUserMessage(id: "local-q", text: "next", attachments: [], at: base.addingTimeInterval(5))
        transcript.updateDelivery(of: "local-q", to: .queued)
        transcript = run([complete("Once up", status: .interrupted)], from: transcript, seq: 10, at: 6)
        #expect(transcript.items.map(\.kindName) == ["assistant", "user"])
        #expect(stoppedFlags(transcript) == [true])
        // The queued message then runs as the next turn, whose reply is not stopped.
        transcript = run([.messageStart(turnID: "t2"), delta("Sure."), complete("Sure.")], from: transcript, seq: 20, at: 7)
        #expect(transcript.items.map(\.kindName) == ["assistant", "user", "assistant"])
        #expect(stoppedFlags(transcript) == [true, false])
    }

    @Test("rewinding to the message of a stopped turn (regenerate, edit) takes the mark with the reply")
    func rewindDropsTheMark() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "u1", text: "tell me", attachments: [], at: base)
        transcript = run([.messageStart(turnID: "t1"), delta("Once"), complete("Once", status: .interrupted)], from: transcript)
        #expect(stoppedFlags(transcript) == [true])
        transcript.truncate(fromItem: "u1")
        #expect(transcript.items.isEmpty)
        transcript.appendLocalUserMessage(id: "u2", text: "tell me", attachments: [], at: base.addingTimeInterval(20))
        transcript = run([.messageStart(turnID: "t2"), delta("Twice"), complete("Twice")], from: transcript, seq: 10, at: 21)
        #expect(stoppedFlags(transcript) == [false])
    }

    @Test("a reload shows the stopped turn the way the live turn did")
    func historyAgreesWithLive() {
        var live = ChatTranscript()
        live.appendLocalUserMessage(id: "u1", text: "tell me", attachments: [], at: base)
        live = run([.messageStart(turnID: "t1"), delta("Once"), complete("Once", status: .interrupted)], from: live)
        let rows = [
            RawMessage(rowID: 1, role: .user, content: "tell me", timestamp: base),
            RawMessage(rowID: 2, role: .assistant, content: "Once", timestamp: base, interrupted: true),
        ]
        let stored = ChatTranscript(history: rows)
        #expect(stoppedFlags(stored) == stoppedFlags(live))
        #expect(stored.items.map(\.kindName) == live.items.map(\.kindName))

        // The history replaces the live items: still one reply, still stopped, no second mark.
        live.replaceHistory(rows)
        #expect(live.items == stored.items)
    }
}
