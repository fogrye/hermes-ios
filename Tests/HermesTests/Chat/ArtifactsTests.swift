import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// The artifacts sheet's model, the per-turn count and "Show in Chat".
@MainActor
@Suite("Artifacts")
struct ArtifactsTests {
    private let folder = "/work"

    private func user(_ id: String, _ text: String = "go") -> TranscriptItem {
        .user(UserMessage(id: id, text: text, timestamp: Date(timeIntervalSince1970: 10)))
    }

    private func assistant(_ id: String, _ text: String) -> TranscriptItem {
        .assistant(AssistantMessage(id: id, text: text, timestamp: Date(timeIntervalSince1970: 20)))
    }

    private func write(_ id: String, path: String) -> TranscriptItem {
        .tool(ToolActivity(
            id: id, name: "write_file", arguments: .object(["path": .string(path), "content": .string("x")]),
            result: .object(["success": .bool(true)]), status: .succeeded, startedAt: Date(timeIntervalSince1970: 15), duration: 1
        ))
    }

    private var items: [TranscriptItem] {
        [
            user("u1"), write("t1", path: "/work/a.txt"), assistant("a1", "done"),
            user("u2"), write("t2", path: "/work/b.py"), write("t3", path: "/work/c.png"), assistant("a2", "again")
        ]
    }

    private func input(_ items: [TranscriptItem]) -> ArtifactsInput {
        ArtifactsInput(
            items: items, folder: folder,
            stamp: .init(itemCount: items.count, lastItemID: items.last?.id, eventCount: 0, folder: folder)
        )
    }

    private func makeModel(index: ArtifactsIndex = ArtifactsIndex(), turn: Int? = nil, items: [TranscriptItem]? = nil) -> ArtifactsModel {
        let suite = UserDefaults(suiteName: "ArtifactsTests-\(UUID().uuidString)") ?? .standard
        let source = input(items ?? self.items)
        return ArtifactsModel(index: index, turn: turn, files: nil, defaults: suite) { source }
    }

    @Test("the first opening derives the list off the main actor; a second opening shows it in its first frame")
    func cachedOnTheChat() async {
        let index = ArtifactsIndex()
        let first = makeModel(index: index)
        #expect(!first.isLoaded)
        #expect(first.isEmpty)
        await first.refresh()
        #expect(first.isLoaded)
        #expect(first.visibleArtifacts.count == 3)

        let second = makeModel(index: index)
        #expect(second.isLoaded, "the cached derivation is there before any refresh")
        #expect(second.visibleArtifacts.count == 3)
    }

    @Test("a changed transcript is derived again; an unchanged one is not")
    func staleStampRederives() async {
        let index = ArtifactsIndex()
        let model = makeModel(index: index)
        await model.refresh()
        let stamp = index.stamp
        await model.refresh()
        #expect(index.stamp == stamp)

        let longer = makeModel(index: index, items: items + [user("u3"), write("t4", path: "/work/d.md")])
        await longer.refresh()
        #expect(longer.visibleArtifacts.count == 4)
        #expect(index.stamp != stamp)
    }

    @Test("a refreshed history with the same length and last item is derived again once the transcript revision moved")
    func revisionRederives() async {
        let index = ArtifactsIndex()
        func make(_ items: [TranscriptItem], revision: Int) -> ArtifactsModel {
            let suite = TestDefaults.make(prefix: "ArtifactsTests")
            let source = ArtifactsInput(
                items: items, folder: folder,
                stamp: .init(itemCount: items.count, lastItemID: items.last?.id, eventCount: 0, folder: folder, revision: revision)
            )
            return ArtifactsModel(index: index, turn: nil, files: nil, defaults: suite) { source }
        }
        let before = make(items, revision: 1)
        await before.refresh()
        #expect(before.visibleArtifacts.count == 3)
        // The same number of items and the same last item, but the history was replaced and one tool call wrote elsewhere.
        var replaced = items
        replaced[1] = write("t1", path: "/work/z.txt")
        let stale = make(replaced, revision: 1)
        await stale.refresh()
        #expect(stale.visibleArtifacts.contains { $0.id == "path:/work/a.txt" }, "unchanged stamp: the cached derivation is kept")
        let fresh = make(replaced, revision: 2)
        await fresh.refresh()
        #expect(fresh.visibleArtifacts.contains { $0.id == "path:/work/z.txt" })
        #expect(!fresh.visibleArtifacts.contains { $0.id == "path:/work/a.txt" })
    }

    @Test("grouping by turn lists each turn's artifacts, newest turn first; a turn filter shows one flat section")
    func grouping() async {
        let model = makeModel()
        await model.refresh()
        model.grouping = .turn
        let sections = model.sections
        #expect(sections.count == 2)
        #expect(sections.first?.rows.count == 2, "the newest turn made two files")
        #expect(sections.last?.rows.count == 1)

        model.turnFilter = 1
        #expect(model.sections.count == 1)
        #expect(model.sections.first?.title == nil)
        #expect(model.sections.first?.rows.map(\.artifact.id) == ["path:/work/a.txt"])
        #expect(model.turnTitle != nil)
    }

    @Test("grouping by kind follows the fixed section order and is remembered")
    func kindSections() async {
        let suite = UserDefaults(suiteName: "ArtifactsTests-\(UUID().uuidString)") ?? .standard
        let source = input(items)
        let model = ArtifactsModel(index: ArtifactsIndex(), files: nil, defaults: suite) { source }
        await model.refresh()
        let kinds = model.sections.compactMap(\.title)
        #expect(kinds == ArtifactKind.allCases.map(\.sectionTitle).filter(kinds.contains))
        model.grouping = .turn
        let reopened = ArtifactsModel(index: ArtifactsIndex(), files: nil, defaults: suite) { source }
        #expect(reopened.grouping == .turn)
    }

    @Test("a turn's artifact count is known when its row is built, and only for the rows that show")
    func turnArtifactCount() {
        let turns = TurnActions.collect(items: items, isRunning: false, cwd: folder)
        #expect(turns["a1"]?.artifactCount == 0, "the earlier turn is not revealed: no count yet")
        #expect(turns["a2"]?.artifactCount == 2)

        let revealed = TurnActions.collect(items: items, isRunning: false, revealed: ["turn-a1"], cwd: folder)
        #expect(revealed["a1"]?.artifactCount == 1)
        #expect(revealed["a2"]?.artifactCount == 2)
    }

    @Test("Show in Chat asks for the row that holds the item; a hidden tool lands on the next shown row")
    func jump() {
        var presentation = RowPresentation()
        presentation.update(items: items, answered: [], requests: [], display: .init(), pinsWindow: true, isRunning: false, cwd: folder)
        let rows = presentation.rows(.init())
        let toolJump = presentation.jump(toItem: "t2", visible: rows)
        #expect(toolJump != nil)
        #expect(toolJump?.rowID == toolJump?.entryID, "a tool row scrolls to itself")
        let replyJump = presentation.jump(toItem: "a2", visible: rows)
        #expect(replyJump?.entryID == TranscriptEntry.blockID(of: "a2", at: 0))
        #expect(presentation.jump(toItem: "missing", visible: rows) == nil)

        var hidden = RowPresentation()
        let display = RowPresentation.Display(showReasoning: true, showTools: false)
        hidden.update(items: items, answered: [], requests: [], display: display, pinsWindow: true, isRunning: false, cwd: folder)
        let landed = hidden.jump(toItem: "t2", visible: hidden.rows(display))
        #expect(landed != nil, "the tool is hidden, the next row that shows takes the jump")
    }

    @Test("two jumps to the same row are different requests, so the transcript scrolls twice")
    func jumpTokensDiffer() {
        let a = TranscriptJump(rowID: "r", entryID: "e")
        let b = TranscriptJump(rowID: "r", entryID: "e")
        #expect(a != b)
    }
}
