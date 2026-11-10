import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

extension ChatViewModel {
    /// The rows without the turn action rows.
    var contentRows: [ChatRow] { rows.filter { if case .turn = $0 { false } else { true } } }
}

@MainActor
@Suite("Turn action rows")
struct TurnActionsTests {
    private func user(_ id: String) -> TranscriptItem {
        .user(UserMessage(id: id, text: "q", attachments: [], timestamp: nil, delivery: .sent))
    }

    private func assistant(_ id: String, _ text: String, streaming: Bool = false) -> TranscriptItem {
        .assistant(AssistantMessage(id: id, text: text, isStreaming: streaming))
    }

    @Test("the final bubble of each finished turn gets a row; the newest is flagged; a running turn has none")
    func collect() {
        let items = [user("row-1"), assistant("row-2", "one"), assistant("row-3", "two"), user("row-4"), assistant("row-5", "three")]
        let turns = TurnActions.collect(items: items, isRunning: false)
        #expect(Set(turns.keys) == ["row-3", "row-5"])
        #expect(TurnActions.text(endingAt: "row-3", in: items) == "one\n\ntwo", "copy takes the whole turn")
        #expect(TurnActions.text(endingAt: "row-5", in: items) == "three", "and only that turn")
        #expect(TurnActions.text(endingAt: "nope", in: items).isEmpty)
        #expect(turns["row-3"]?.isLast == false)
        #expect(turns["row-5"]?.isLast == true)
        #expect(turns["row-5"]?.rowID == 5)

        let running = TurnActions.collect(items: items, isRunning: true)
        #expect(Set(running.keys) == ["row-3"], "the running turn has no row yet")
        #expect(TurnActions.collect(items: [user("row-1"), assistant("live-1", "x", streaming: true)], isRunning: false).isEmpty)
    }

    @Test("finished turns are reused between batches; only a turn whose items changed is worked out again")
    func cacheReusesFinishedTurns() {
        let cache = TurnActionsCache()
        var items = [user("row-1"), assistant("row-2", "one"), user("row-3"), assistant("row-4", "two")]
        let first = TurnActions.collect(items: items, isRunning: false, revealed: ["turn-row-2"], cache: cache)
        #expect(cache.derivations == 2, "the revealed turn and the newest one were derived")

        // The next turn streams: the earlier turns are compared, not derived again.
        items += [user("row-5"), assistant("live-1", "th", streaming: true)]
        for text in ["thr", "thre", "three"] {
            items[5] = assistant("live-1", text, streaming: true)
            _ = TurnActions.collect(items: items, isRunning: true, revealed: ["turn-row-2"], cache: cache)
        }
        #expect(cache.derivations == 2, "a running newest turn has no row, so nothing is derived for it")

        items[5] = assistant("row-6", "three")
        let done = TurnActions.collect(items: items, isRunning: false, revealed: ["turn-row-2"], cache: cache)
        #expect(cache.derivations == 3, "only the turn that just finished was derived")
        #expect(done["row-2"] == first["row-2"] && done["row-4"]?.isLast == false && done["row-6"]?.isLast == true)

        // A turn that changes (a reloaded history) is derived again.
        items[1] = assistant("row-2", "one, edited")
        _ = TurnActions.collect(items: items, isRunning: false, revealed: ["turn-row-2"], cache: cache)
        #expect(cache.derivations == 4)
    }

    @Test("rows: the newest turn always shows its row, earlier ones only once revealed")
    func rows() {
        let items = [user("row-1"), assistant("row-2", "one"), user("row-3"), assistant("row-4", "two")]
        func turnRows(_ revealed: Set<String>) -> [String] {
            ChatRow.build(items: items, answered: [], requests: [], isRunning: false, revealedTurns: revealed).compactMap {
                if case let .turn(turn) = $0 { turn.id } else { nil }
            }
        }
        #expect(turnRows([]) == ["turn-row-4"])
        #expect(turnRows(["turn-row-2"]) == ["turn-row-2", "turn-row-4"])
    }

    @Test("a branch through a turn keeps the visible user and assistant rows up to it")
    func branchCount() {
        func row(_ id: Int, _ role: RawMessage.Role, _ content: String) -> RawMessage {
            RawMessage(rowID: id, role: role, content: content, timestamp: Date(timeIntervalSince1970: Double(id)))
        }
        let rows = [
            row(1, .user, "a"), row(2, .assistant, ""), row(3, .tool, "t"), row(4, .assistant, "b"), row(5, .user, "c"),
            row(6, .assistant, "d")
        ]
        #expect(ChatViewModel.branchCount(rows: rows, throughRowID: 4) == 2)
        #expect(ChatViewModel.branchCount(rows: rows, throughRowID: 6) == 4)
    }
}
