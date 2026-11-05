import HermesChat
import Testing
@testable import Hermes

struct TranscriptWindowTests {
    private func user(_ id: String, chars: Int = 10) -> ChatRow {
        .user(UserMessage(id: id, text: String(repeating: "u", count: chars)))
    }

    private func answer(_ id: String, chars: Int = 10) -> ChatRow {
        .assistant(AssistantMessage(id: id, text: String(repeating: "a", count: chars)))
    }

    private func toolRow(_ id: String, count: Int = 1) -> ChatRow {
        .tools(id: "tools-\(id)", (0..<count).map { ToolActivity(id: "\(id)-\($0)", name: "terminal", status: .succeeded) })
    }

    /// `turns` of user → tools → answer, so rows are `u0 t0 a0 u1 t1 a1 …`.
    private func conversation(turns: Int) -> [ChatRow] {
        (0..<turns).flatMap { [user("u\($0)"), toolRow("t\($0)"), answer("a\($0)")] }
    }

    /// Enough turns (three rows of weight one each) to make several pages.
    private static let longTurns = TranscriptWindow.pageWeight

    @Test("a typical chat is rendered whole: it never pages")
    func typicalChatIsWhole() {
        let rows = conversation(turns: 150)
        #expect(TranscriptWindow.pageStart(before: rows.count, in: rows) == 0)
    }

    @Test("a short transcript is shown whole")
    func shortTranscript() {
        let rows = conversation(turns: 2)
        #expect(TranscriptWindow.pageStart(before: rows.count, in: rows) == 0)
        #expect(TranscriptWindow.start(in: rows, anchorID: nil) == 0)
        #expect(TranscriptWindow.pageStart(before: 0, in: []) == 0)
    }

    @Test("a long transcript opens on the newest page, starting at a user prompt")
    func newestPage() {
        let rows = conversation(turns: Self.longTurns)
        let start = TranscriptWindow.pageStart(before: rows.count, in: rows)
        #expect(start > 0)
        #expect(rows.count - start >= TranscriptWindow.minimumRows)
        #expect(rows.count - start < rows.count / 2, "only a recent window")
        if case .user = rows[start] {} else { Issue.record("the window opens mid-turn at \(rows[start].id)") }
    }

    @Test("heavy rows shrink the window but never below the minimum row count")
    func weightedWindow() {
        let light = conversation(turns: Self.longTurns)
        let heavy = (0..<40).flatMap { [user("u\($0)"), answer("a\($0)", chars: TranscriptWindow.charactersPerUnit * 30)] }
        let lightCount = light.count - TranscriptWindow.pageStart(before: light.count, in: light)
        let heavyCount = heavy.count - TranscriptWindow.pageStart(before: heavy.count, in: heavy)
        #expect(heavyCount < lightCount)
        #expect(heavyCount >= TranscriptWindow.minimumRows)
    }

    @Test("a tool group is one row and is never split by the window")
    func toolGroupsStayWhole() {
        let rows = [user("u0"), toolRow("t0", count: 6), answer("a0")] + conversation(turns: Self.longTurns)
        let start = TranscriptWindow.pageStart(before: rows.count, in: rows)
        for row in rows[start...] {
            if case let .tools(_, tools) = row, row.id == "tools-t0" { #expect(tools.count == 6) }
        }
    }

    @Test("revealing moves the cut strictly earlier by a page and eventually reaches the top")
    func reveal() {
        let rows = conversation(turns: Self.longTurns)
        var start = TranscriptWindow.pageStart(before: rows.count, in: rows)
        var steps = 0
        while start > 0 {
            let next = TranscriptWindow.revealedStart(in: rows, from: start)
            #expect(next < start)
            #expect(start - next >= 1)
            start = next
            steps += 1
            #expect(steps < rows.count, "terminates")
        }
        #expect(steps > 1, "several pages, not one jump")
        #expect(TranscriptWindow.revealedStart(in: rows, from: 0) == 0)
    }

    @Test("the anchor keeps the window in place while rows stream in, and falls back to the newest page when it is gone")
    func anchor() {
        var rows = conversation(turns: Self.longTurns)
        let start = TranscriptWindow.pageStart(before: rows.count, in: rows)
        let anchor = rows[start].id

        rows.append(contentsOf: [user("new-u"), answer("new-a", chars: 5_000)])
        #expect(TranscriptWindow.start(in: rows, anchorID: anchor) == start, "appending never slides the window")
        #expect(TranscriptWindow.start(in: rows, anchorID: anchor) < rows.count - 1, "the streaming row is always inside")

        let gone = rows.filter { $0.id != anchor }
        #expect(TranscriptWindow.start(in: gone, anchorID: anchor) == TranscriptWindow.pageStart(before: gone.count, in: gone))
    }

    @Test("an old answer does not open the window without its question when a prompt is within reach")
    func alignsToPrompt() {
        let rows = [user("u0"), answer("a0"), answer("a1"), answer("a2")] + Array(repeating: answer("x"), count: 1)
        #expect(TranscriptWindow.aligned(2, in: rows) == 0)
        #expect(TranscriptWindow.aligned(0, in: rows) == 0)
    }
}
