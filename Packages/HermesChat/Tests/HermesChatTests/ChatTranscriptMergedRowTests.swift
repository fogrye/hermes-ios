import Foundation
import HermesCore
import Testing
@testable import HermesChat

private extension ChatTranscript {
    var userTexts: [String] { items.compactMap { if case let .user(message) = $0 { message.text } else { nil } } }
}

/// Two messages sent into one busy chat at the same moment can reach the store as one row, "theirs\n\nmine" (Hermes 1.1.2
/// merges them into one admission). The phone's own bubble is in that row and must not stand beside it.
@Suite("ChatTranscript – a message the server merged with another")
struct ChatTranscriptMergedRowTests {
    private let base = Date(timeIntervalSince1970: 4_000_000)

    private func row(_ id: Int, _ text: String, at seconds: Double, role: RawMessage.Role = .user) -> RawMessage {
        RawMessage(rowID: id, role: role, content: text, timestamp: base.addingTimeInterval(seconds))
    }

    private func chat(sending text: String, delivery: UserMessage.Delivery) -> ChatTranscript {
        var transcript = ChatTranscript(history: [row(1, "hello", at: 0), row(2, "hi", at: 1, role: .assistant)])
        transcript.appendLocalUserMessage(id: "local-1", text: text, attachments: [], at: base.addingTimeInterval(10), delivery: delivery)
        return transcript
    }

    private func stored(_ merged: String) -> ProjectedHistory {
        ProjectedHistory(rows: [row(1, "hello", at: 0), row(2, "hi", at: 1, role: .assistant), row(3, merged, at: 10)])
    }

    @Test(arguments: ["theirs\n\nmine", "mine\n\ntheirs"], [UserMessage.Delivery.sent, .queued])
    func theMergedRowReplacesThePhonesBubble(merged: String, delivery: UserMessage.Delivery) {
        var transcript = chat(sending: "mine", delivery: delivery)
        transcript.setRunning(true, at: base.addingTimeInterval(11))
        #expect(transcript.adoptStoredUserMessages(from: stored(merged)) == .adopted)
        #expect(transcript.userTexts == ["hello", merged])
        #expect(transcript.adoptStoredUserMessages(from: stored(merged)) == .upToDate)
    }

    /// The bubble went up while an earlier turn was still answering, and that reply came in under it: the merged row's place
    /// is after the reply, which only the stored history can say.
    @Test func aBubbleWithAReplyUnderItIsPlacedByTheStoredHistory() {
        var transcript = chat(sending: "mine", delivery: .queued)
        transcript.setRunning(true, at: base.addingTimeInterval(11))
        let reply = GatewayEvent.Kind.messageDelta(text: "long reply", segment: 0, turnID: "t")
        transcript.apply(GatewayEvent(sessionID: "s", seq: 1, kind: reply), at: base.addingTimeInterval(12))
        transcript.setRunning(false, at: base.addingTimeInterval(20))
        let history = ProjectedHistory(rows: [
            row(1, "hello", at: 0), row(2, "hi", at: 1, role: .assistant),
            row(3, "long reply", at: 12, role: .assistant), row(4, "theirs\n\nmine", at: 21),
        ])
        #expect(transcript.adoptStoredUserMessages(from: history) == .needsReload)
        transcript.replaceHistory(history)
        #expect(transcript.userTexts == ["hello", "theirs\n\nmine"])
        #expect(transcript.items.last.map { if case .user = $0 { true } else { false } } == true)
    }

    @Test func aReloadDoesNotKeepTheQueuedBubbleBesideTheMergedRow() {
        var transcript = chat(sending: "mine", delivery: .queued)
        transcript.replaceHistory(stored("theirs\n\nmine"))
        #expect(transcript.userTexts == ["hello", "theirs\n\nmine"])
    }

    @Test func bothMessagesOfThePhoneGoIntoOneRow() {
        var transcript = chat(sending: "one", delivery: .queued)
        transcript.appendLocalUserMessage(id: "local-2", text: "two", attachments: [], at: base.addingTimeInterval(11), delivery: .queued)
        transcript.replaceHistory(stored("one\n\ntwo"))
        #expect(transcript.userTexts == ["hello", "one\n\ntwo"])
    }

    /// A part of a paragraph, or a message that never arrived, is no match.
    @Test func onlyWholeParagraphsOfAMessageThatLeftCount() {
        var partial = chat(sending: "mine", delivery: .queued)
        partial.replaceHistory(stored("theirs\n\nnot mine"))
        #expect(partial.userTexts == ["hello", "theirs\n\nnot mine", "mine"])
        var failed = chat(sending: "mine", delivery: .failed("x"))
        failed.replaceHistory(stored("theirs\n\nmine"))
        #expect(failed.userTexts == ["hello", "theirs\n\nmine", "mine"])
    }

    /// Another client's message that merely contains a paragraph the phone sent earlier keeps both, the earlier one first.
    @Test func anEarlierExactRowTakesTheMessageFirst() {
        var transcript = chat(sending: "yes", delivery: .sent)
        transcript.setRunning(true, at: base.addingTimeInterval(40))
        let history = ProjectedHistory(rows: [
            row(1, "hello", at: 0), row(2, "hi", at: 1, role: .assistant), row(3, "yes", at: 10),
            row(4, "ok", at: 20, role: .assistant), row(5, "notes\n\nyes", at: 30),
        ])
        #expect(transcript.adoptStoredUserMessages(from: history) != .upToDate)
        #expect(transcript.userTexts.contains("yes"))
    }
}
