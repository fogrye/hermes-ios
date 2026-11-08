import HermesChat
import HermesMarkdown
import Testing
@testable import Hermes

/// A reply is laid out block by block: a long one is many small entries, never one row thousands of points tall.
@MainActor
@Suite("TranscriptEntry")
struct TranscriptEntryTests {
    private func reply(_ id: String, _ text: String, streaming: Bool = false) -> ChatRow {
        .assistant(AssistantMessage(id: id, text: text, isStreaming: streaming))
    }

    private func user(_ id: String) -> ChatRow { .user(UserMessage(id: id, text: "question")) }

    private let text = "First paragraph.\n\nSecond paragraph.\n\n```swift\nlet x = 1\n```\n\n- one\n- two\n"

    @Test("a reply becomes one entry per Markdown block, with a stable id each")
    func replyIsCutIntoBlocks() {
        let entries = TranscriptEntry.entries(of: [user("u"), reply("a", text)], replies: ReplyBlocks())
        #expect(entries.map(\.id) == ["u", "a#0", "a#1", "a#2", "a#3"])
        guard case let .block(messageID, index, block, _, _) = entries[3].content else {
            Issue.record("expected a block entry")
            return
        }
        #expect(messageID == "a")
        #expect(index == 2)
        #expect(block == .codeBlock(language: "swift", code: "let x = 1"))
    }

    @Test("space above an entry: none at the top, a row gap between rows, a block gap inside a reply")
    func gaps() {
        let entries = TranscriptEntry.entries(of: [reply("a", text), user("u"), reply("b", "one\n\ntwo")], replies: ReplyBlocks())
        #expect(entries.map(\.gap) == [0, 10, 10, 10, 16, 16, 10])
        #expect(TranscriptEntry.rowGap == 16)
        #expect(TranscriptEntry.blockGap == 10)
    }

    @Test("rows other than replies are one entry with the row's own id")
    func rowsAreOneEntryEach() {
        let notice = ChatRow.notice(TranscriptNotice(id: "n", kind: .info, message: "Model changed"))
        let entries = TranscriptEntry.entries(of: [user("u"), notice], replies: ReplyBlocks())
        #expect(entries.map(\.id) == ["u", "n"])
        #expect(entries.allSatisfy { if case .row = $0.content { true } else { false } })
    }

    @Test("a reply without text yet is one empty entry that keeps the row's place")
    func emptyReplyKeepsItsPlace() {
        let entries = TranscriptEntry.entries(of: [user("u"), reply("a", "", streaming: true)], replies: ReplyBlocks())
        #expect(entries.map(\.id) == ["u", "a#0"])
        guard case let .block(_, _, block, isStreaming, _) = entries[1].content else {
            Issue.record("expected a block entry")
            return
        }
        #expect(block == nil)
        #expect(isStreaming)
        #expect(entries[1].gap == 16)
    }

    @Test("blocks that were already there keep their ids and content while the reply streams on")
    func streamingAppendsBlocks() {
        let replies = ReplyBlocks()
        let before = TranscriptEntry.entries(of: [reply("a", "One.\n\nTwo.", streaming: true)], replies: replies)
        let after = TranscriptEntry.entries(of: [reply("a", "One.\n\nTwo.\n\nThree.", streaming: true)], replies: replies)
        #expect(before.map(\.id) == ["a#0", "a#1"])
        #expect(after.map(\.id) == ["a#0", "a#1", "a#2"])
        #expect(before[0] == after[0])
        // Only the final block of a reply is `isLast` (its code fence may still be open); the one before it is settled.
        guard case let .block(_, _, oldBlock, _, wasLast) = before[1].content,
              case let .block(_, _, newBlock, _, isLast) = after[1].content,
              case let .block(_, _, _, _, thirdIsLast) = after[2].content
        else {
            Issue.record("expected block entries")
            return
        }
        #expect(oldBlock == newBlock)
        #expect(wasLast && !isLast && thirdIsLast)
    }

    @Test("the first block is the start of the reply")
    func replyStart() {
        let entries = TranscriptEntry.entries(of: [user("u"), reply("a", text)], replies: ReplyBlocks())
        #expect(entries.map(\.isReplyStart) == [false, true, false, false, false])
        #expect(entries.map(\.ownerID) == ["u", "a", "a", "a", "a"])
    }

    @Test("the presentation lays the window out as entries")
    func presentationEntries() {
        var presentation = RowPresentation()
        presentation.update(
            items: [.user(UserMessage(id: "u", text: "hi")), .assistant(AssistantMessage(id: "a", text: "One.\n\nTwo."))],
            answered: [], requests: [], display: .init(), pinsWindow: true, isRunning: false
        )
        // The finished turn's action row follows the reply.
        #expect(presentation.entries(.init()).map(\.id).prefix(3) == ["u", "a#0", "a#1"])
        #expect(presentation.rows(.init()).map(\.id).prefix(2) == ["u", "a"])
    }
}
