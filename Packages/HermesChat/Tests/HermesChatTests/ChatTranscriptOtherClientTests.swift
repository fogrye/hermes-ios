import Foundation
import HermesCore
import Testing
@testable import HermesChat

/// A user message another client sent is no gateway event: it comes from the stored rows.
private extension ChatTranscript {
    var userTexts: [String] { items.compactMap { if case let .user(message) = $0 { message.text } else { nil } } }
    var assistantTexts: [String] { items.compactMap { if case let .assistant(message) = $0 { message.text } else { nil } } }
}

@Suite("ChatTranscript – messages another client sent")
struct ChatTranscriptOtherClientTests {
    private let base = Date(timeIntervalSince1970: 3_000_000)

    private func rows(_ extra: [RawMessage] = []) -> [RawMessage] {
        [
            RawMessage(rowID: 1, role: .user, content: "first", timestamp: base),
            RawMessage(rowID: 2, role: .assistant, content: "reply", timestamp: base.addingTimeInterval(1)),
        ] + extra
    }

    private func running(_ transcript: ChatTranscript = ChatTranscript(history: [])) -> ChatTranscript {
        var transcript = transcript
        transcript.apply(GatewayEvent(sessionID: "s", seq: 1, kind: .messageStart(turnID: "t")), at: base.addingTimeInterval(10))
        return transcript
    }

    private let photo = RawMessage(
        rowID: 3, role: .user, content: "look\n@image:/home/images/upload_a.png", timestamp: Date(timeIntervalSince1970: 3_000_010)
    )

    @Test("the message of a turn that started elsewhere stands before the turn's output, with its picture")
    func adoptsNewestUserMessage() {
        var transcript = running(ChatTranscript(history: rows()))
        transcript.apply(
            GatewayEvent(sessionID: "s", seq: 2, kind: .messageDelta(text: "streaming", segment: 0, turnID: "t")),
            at: base.addingTimeInterval(11)
        )
        let result = transcript.adoptStoredUserMessages(from: ProjectedHistory(rows: rows([photo])))
        #expect(result == .adopted)
        #expect(transcript.userTexts == ["first", "look"])
        #expect(transcript.items.map(\.kindName) == ["user", "assistant", "user", "assistant"])
        guard case let .user(message) = transcript.items[2] else { return fail("user expected") }
        #expect(message.attachments.map(\.path) == ["/home/images/upload_a.png"])
        #expect(message.delivery == .sent)
        // More output of the turn lands after the message, in its own item.
        transcript.apply(
            GatewayEvent(sessionID: "s", seq: 3, kind: .messageDelta(text: " more", segment: 0, turnID: "t")),
            at: base.addingTimeInterval(12)
        )
        #expect(transcript.assistantTexts.last == "streaming more")
        #expect(transcript.items.count == 4)
        #expect(transcript.adoptStoredUserMessages(from: ProjectedHistory(rows: rows([photo]))) == .upToDate)
    }

    @Test("a message this device sent is known by its row id or by its text, never adopted twice")
    func ownMessagesAreKnown() {
        var transcript = ChatTranscript(history: rows())
        transcript.appendLocalUserMessage(id: "local-1", text: "look", attachments: [], at: base.addingTimeInterval(9))
        transcript = running(transcript)
        #expect(transcript.adoptStoredUserMessages(from: ProjectedHistory(rows: rows([photo]))) == .upToDate)
        #expect(transcript.adoptStoredUserMessages(from: ProjectedHistory(rows: rows([photo])), knownRowIDs: [3]) == .upToDate)
        #expect(transcript.userTexts == ["first", "look"])
    }

    @Test("without a running turn, or with several messages missing, the stored history has to replace the transcript")
    func asksForReload() {
        var idle = ChatTranscript(history: rows())
        #expect(idle.adoptStoredUserMessages(from: ProjectedHistory(rows: rows([photo]))) == .needsReload)
        #expect(idle.userTexts == ["first"], "nothing is guessed into place")

        let second = RawMessage(rowID: 4, role: .user, content: "again", timestamp: Date(timeIntervalSince1970: 3_000_011))
        var busy = running(ChatTranscript(history: rows()))
        #expect(busy.adoptStoredUserMessages(from: ProjectedHistory(rows: rows([photo, second]))) == .needsReload)
    }

    @Test("a transcript that already holds every stored message is up to date")
    func upToDate() {
        var transcript = running(ChatTranscript(history: rows()))
        #expect(transcript.adoptStoredUserMessages(from: ProjectedHistory(rows: rows())) == .upToDate)
    }

    @Test("a user message the stored rows no longer hold (edited or truncated elsewhere) asks for a reload, even while a turn runs")
    func editedElsewhereAsksForReload() {
        let edited = [
            RawMessage(rowID: 7, role: .user, content: "edited", timestamp: base.addingTimeInterval(20)),
            RawMessage(rowID: 8, role: .assistant, content: "again", timestamp: base.addingTimeInterval(21)),
        ]
        var busy = running(ChatTranscript(history: rows()))
        #expect(busy.adoptStoredUserMessages(from: ProjectedHistory(rows: edited), tailIsComplete: true) == .needsReload)
        #expect(busy.userTexts == ["first"], "nothing is guessed into place")
        var idle = ChatTranscript(history: rows())
        #expect(idle.adoptStoredUserMessages(from: ProjectedHistory(rows: edited), tailIsComplete: true) == .needsReload)
        // A tail that does not reach back to the transcript's rows says nothing about them.
        var window = ChatTranscript(history: rows())
        #expect(window.adoptStoredUserMessages(from: ProjectedHistory(rows: [edited[1]]), tailIsComplete: false) == .upToDate)
    }

    private func streaming(_ text: String, seq: Int) -> GatewayEvent {
        GatewayEvent(sessionID: "s", seq: seq, kind: .messageDelta(text: text, segment: 0, turnID: "t"))
    }

    @Test("an edit made elsewhere replaces the old turns while its turn runs, under the output the turn has so far")
    func editedWhileItsTurnRuns() {
        var transcript = running(ChatTranscript(history: rows()))
        transcript.apply(streaming("new reply", seq: 2), at: base.addingTimeInterval(21))
        // The store holds the edited message and, already, the half the turn wrote of its reply.
        let stored = [
            RawMessage(rowID: 7, role: .user, content: "edited", timestamp: base.addingTimeInterval(20)),
            RawMessage(rowID: 8, role: .assistant, content: "new", timestamp: base.addingTimeInterval(21)),
        ]
        let placed = transcript.replaceHistoryBeneathRunningTurn(from: ProjectedHistory(rows: stored), at: base.addingTimeInterval(22))
        #expect(placed)
        #expect(transcript.userTexts == ["edited"])
        #expect(transcript.items.map(\.id).first == "row-7")
        #expect(transcript.items.map(\.kindName) == ["user", "assistant"], "the reply is the events', not the store's half of it")
        #expect(transcript.assistantTexts == ["new reply"])
        #expect(transcript.isRunning)
        // The turn goes on into the same bubble and ends as any turn does.
        transcript.apply(streaming(" and more", seq: 3), at: base.addingTimeInterval(23))
        #expect(transcript.assistantTexts == ["new reply and more"])
        transcript.apply(
            GatewayEvent(sessionID: "s", seq: 4, kind: .messageComplete(MessageCompletion(text: "new reply and more", status: .complete))),
            at: base.addingTimeInterval(24)
        )
        #expect(!transcript.isRunning)
        #expect(transcript.items.map(\.kindName) == ["user", "assistant"])
        #expect(transcript.userTexts == ["edited"])
    }

    @Test("an edit of a later message keeps the turns before it")
    func editedLaterWhileItsTurnRuns() {
        let history = rows([
            RawMessage(rowID: 3, role: .user, content: "second", timestamp: base.addingTimeInterval(2)),
            RawMessage(rowID: 4, role: .assistant, content: "second reply", timestamp: base.addingTimeInterval(3)),
        ])
        var transcript = running(ChatTranscript(history: history))
        transcript.apply(streaming("fresh", seq: 2), at: base.addingTimeInterval(21))
        let stored = rows([RawMessage(rowID: 7, role: .user, content: "second, edited", timestamp: base.addingTimeInterval(20))])
        let placed = transcript.replaceHistoryBeneathRunningTurn(from: ProjectedHistory(rows: stored))
        #expect(placed)
        #expect(transcript.userTexts == ["first", "second, edited"])
        #expect(transcript.items.map(\.kindName) == ["user", "assistant", "user", "assistant"])
        #expect(transcript.assistantTexts == ["reply", "fresh"])
    }

    @Test("without a running turn, or without a message that is new here, nothing is placed and nothing changes")
    func nothingToPlaceBy() {
        let edited = [RawMessage(rowID: 7, role: .user, content: "edited", timestamp: base.addingTimeInterval(20))]
        var idle = ChatTranscript(history: rows())
        let idlePlaced = idle.replaceHistoryBeneathRunningTurn(from: ProjectedHistory(rows: edited))
        #expect(!idlePlaced)
        #expect(idle.userTexts == ["first"])
        var busy = running(ChatTranscript(history: rows()))
        let before = busy
        let busyPlaced = busy.replaceHistoryBeneathRunningTurn(from: ProjectedHistory(rows: rows()))
        #expect(!busyPlaced)
        #expect(busy == before)
    }
}
