import Foundation
import HermesCore
import Testing
@testable import HermesChat

/// The reply start: the first assistant bubble of the newest turn, whoever sent the message that started it. A client lands
/// it at the top of the screen while the reply streams, and arms that stop for every turn (`turnCount`).
@Suite("ChatTranscript – reply start")
struct ChatTranscriptReplyStartTests {
    private let base = Date(timeIntervalSince1970: 4_000_000)

    private final class Feed {
        var transcript: ChatTranscript
        private var seq = 0
        private let base: Date

        init(_ transcript: ChatTranscript, base: Date) {
            self.transcript = transcript
            self.base = base
        }

        func send(_ kind: GatewayEvent.Kind) {
            seq += 1
            transcript.apply(GatewayEvent(sessionID: "s", seq: seq, kind: kind), at: base.addingTimeInterval(Double(seq)))
        }

        func start(_ turn: String = "t") { send(.messageStart(turnID: turn)) }
        func delta(_ text: String, segment: Int = 0, turn: String = "t") {
            send(.messageDelta(text: text, segment: segment, turnID: turn))
        }

        func tool(_ id: String) {
            send(.toolStart(ToolStart(toolID: id, name: "terminal", context: "ls")))
            send(.toolComplete(ToolCompletion(toolID: id, name: "terminal", duration: 0.1, result: .object(["exit_code": .number(0)]))))
        }
    }

    private var history: [RawMessage] {
        [
            RawMessage(rowID: 1, role: .user, content: "first", timestamp: base),
            RawMessage(rowID: 2, role: .assistant, content: "old reply", timestamp: base.addingTimeInterval(1)),
        ]
    }

    private func assistantID(_ transcript: ChatTranscript, _ index: Int) -> String? {
        transcript.items.compactMap { item -> String? in
            if case let .assistant(message) = item { message.id } else { nil }
        }[index]
    }

    @Test("a history alone has no reply start: nothing is landing")
    func historyHasNone() {
        let transcript = ChatTranscript(history: history)
        #expect(transcript.replyStartID == nil)
        #expect(transcript.turnCount == 0)
    }

    @Test("a message of this device: the reply start is the first bubble of its turn, and it stays while the turn streams on")
    func ownSend() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.transcript.appendLocalUserMessage(id: "local-1", text: "go", attachments: [], at: base.addingTimeInterval(5))
        #expect(feed.transcript.replyStartID == nil)
        feed.start()
        feed.send(.reasoningDelta(text: "thinking"))
        feed.tool("c1")
        #expect(feed.transcript.replyStartID == nil, "reasoning and tools are no reply")
        feed.delta("Here ")
        let first = feed.transcript.replyStartID
        #expect(first != nil && first == assistantID(feed.transcript, 1))
        feed.delta("it is.")
        feed.tool("c2")
        feed.delta("More.", segment: 1)
        #expect(feed.transcript.replyStartID == first, "a later bubble of the turn never takes it over")
        #expect(feed.transcript.turnCount == 1)
    }

    @Test("a turn another client sent: its own first bubble, not the reply of the turn before")
    func foreignTurn() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start("other")
        #expect(feed.transcript.turnCount == 1)
        #expect(feed.transcript.replyStartID == nil, "the old reply is no target")
        feed.send(.reasoningDelta(text: "thinking"))
        feed.tool("c1")
        feed.delta("The answer.", turn: "other")
        #expect(feed.transcript.replyStartID != nil)
        #expect(feed.transcript.replyStartID == assistantID(feed.transcript, 1))
        #expect(feed.transcript.replyStartID != assistantID(feed.transcript, 0))
    }

    @Test("the message another client sent arrives after the output started: the reply start stays where it is")
    func adoptedMessageDoesNotMoveIt() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start("other")
        feed.delta("Streaming.", turn: "other")
        let first = feed.transcript.replyStartID
        let stored = history + [RawMessage(rowID: 3, role: .user, content: "from elsewhere", timestamp: base.addingTimeInterval(10))]
        #expect(feed.transcript.adoptStoredUserMessages(from: ProjectedHistory(rows: stored)) == .adopted)
        #expect(feed.transcript.replyStartID == first)
    }

    @Test("commentary before the tool calls is the reply start: the answer after them does not replace it")
    func commentaryFirst() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start()
        feed.delta("Let me look.")
        feed.send(.messageInterim(text: "Let me look."))
        let first = feed.transcript.replyStartID
        #expect(first != nil)
        feed.tool("c1")
        feed.delta("Here is the result.", segment: 1)
        #expect(feed.transcript.replyStartID == first)
        #expect(feed.transcript.items.compactMap { if case let .assistant(message) = $0 { message.text } else { nil } }.count == 3)
    }

    @Test("a commentary that only arrives as message.interim is the reply start too")
    func interimOnly() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start()
        feed.send(.messageInterim(text: "On it."))
        #expect(feed.transcript.replyStartID == assistantID(feed.transcript, 1))
    }

    @Test("a message that goes into the running turn (steered) makes the next bubble the reply start")
    func steeredMessage() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start()
        feed.delta("Working on it.")
        let first = feed.transcript.replyStartID
        feed.transcript.appendLocalUserMessage(id: "local-2", text: "also this", attachments: [], at: base.addingTimeInterval(20))
        #expect(feed.transcript.replyStartID == nil)
        feed.transcript.acceptMidTurnMessage(id: "local-2", as: .steered, at: base.addingTimeInterval(21))
        #expect(feed.transcript.replyStartID == nil)
        feed.delta("Taking that in.", segment: 1)
        #expect(feed.transcript.replyStartID != nil)
        #expect(feed.transcript.replyStartID != first)
        #expect(feed.transcript.replyStartID == assistantID(feed.transcript, 2))
    }

    @Test("a reply that arrives whole with message.complete is the reply start")
    func replyInComplete() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start()
        feed.tool("c1")
        feed.send(.messageComplete(MessageCompletion(text: "All of it.", status: .complete)))
        #expect(feed.transcript.replyStartID == assistantID(feed.transcript, 1))
        #expect(feed.transcript.replyStartID != nil)
    }

    @Test("a completion nobody announced starts a turn and its text is the reply start")
    func completionWithoutStart() {
        let asked = [RawMessage(rowID: 1, role: .user, content: "asked", timestamp: base)]
        let feed = Feed(ChatTranscript(history: asked), base: base)
        feed.send(.messageComplete(MessageCompletion(text: "Out of the blue.", status: .complete)))
        #expect(feed.transcript.turnCount == 1)
        #expect(feed.transcript.replyStartID == assistantID(feed.transcript, 0))
        #expect(feed.transcript.replyStartID != nil)
    }

    @Test("the final bubble that is the reply start is re-keyed with message.complete: the reply start follows")
    func rekeyed() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start()
        feed.delta("The whole answer.")
        let live = feed.transcript.replyStartID
        feed.send(.messageComplete(MessageCompletion(text: "The whole answer.", status: .complete, finalAssistantRowID: 7)))
        #expect(live != nil && live != "row-7")
        #expect(feed.transcript.replyStartID == "row-7")
        #expect(feed.transcript.replyStartID == assistantID(feed.transcript, 1))
    }

    @Test("events without a message.start begin a turn: it counts and the first bubble is the reply start")
    func lazyTurn() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.send(.reasoningDelta(text: "joined mid-turn"))
        #expect(feed.transcript.turnCount == 1)
        feed.delta("Going on.")
        #expect(feed.transcript.replyStartID == assistantID(feed.transcript, 1))
    }

    @Test("a start announced again counts once; the next turn counts and starts over")
    func countsTurns() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start("a")
        feed.start("a")
        #expect(feed.transcript.turnCount == 1)
        feed.delta("One.", turn: "a")
        let first = feed.transcript.replyStartID
        feed.send(.messageComplete(MessageCompletion(text: "One.", status: .complete, finalAssistantRowID: 9)))
        feed.start("b")
        #expect(feed.transcript.turnCount == 2)
        #expect(feed.transcript.replyStartID == nil)
        feed.delta("Two.", turn: "b")
        #expect(feed.transcript.replyStartID != nil && feed.transcript.replyStartID != first)
    }

    @Test("replacing the history or rewinding clears the reply start")
    func cleared() {
        let feed = Feed(ChatTranscript(history: history), base: base)
        feed.start()
        feed.delta("Text.")
        #expect(feed.transcript.replyStartID != nil)
        feed.transcript.replaceHistory(history)
        #expect(feed.transcript.replyStartID == nil)
        feed.transcript.appendLocalUserMessage(id: "local-9", text: "again", attachments: [], at: base.addingTimeInterval(50))
        feed.start("n")
        feed.delta("Fresh.", turn: "n")
        #expect(feed.transcript.replyStartID != nil)
        feed.transcript.truncate(fromItem: "row-1")
        #expect(feed.transcript.replyStartID == nil)
    }
}
