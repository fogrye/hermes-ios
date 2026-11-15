import HermesCore
import Testing
@testable import Hermes

@MainActor
struct ChatFilterTests {
    private let rows = [
        SessionSummary(id: "a", unread: true), SessionSummary(id: "b"), SessionSummary(id: "c", unread: true),
    ]

    @Test func allKeepsEverything() {
        #expect(ChatFilter.all.apply(to: rows, waiting: { _ in false }, running: { _ in false }).map(\.id) == ["a", "b", "c"])
    }

    @Test func waitingRunningAndUnreadKeepTheirRowsInOrder() {
        #expect(ChatFilter.waiting.apply(to: rows, waiting: { $0.id == "b" }, running: { _ in true }).map(\.id) == ["b"])
        #expect(ChatFilter.running.apply(to: rows, waiting: { _ in true }, running: { $0.id != "b" }).map(\.id) == ["a", "c"])
        #expect(ChatFilter.unread.apply(to: rows, waiting: { _ in false }, running: { _ in false }).map(\.id) == ["a", "c"])
    }

    @Test func sectionsKeepOrderAndEmptyOnesGo() {
        let sections = [
            SessionSection(key: .pinned, title: "Pinned", sessions: [rows[1]]),
            SessionSection(key: .today, title: "Today", sessions: [rows[0], rows[2]]),
        ]
        let kept = ChatFilter.unread.apply(to: sections, waiting: { _ in false }, running: { _ in false })
        #expect(kept.map(\.key) == [.today])
        #expect(kept[0].sessions.map(\.id) == ["a", "c"])
    }
}
