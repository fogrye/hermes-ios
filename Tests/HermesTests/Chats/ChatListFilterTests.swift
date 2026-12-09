import Foundation
import HermesCore
import Testing
@testable import Hermes

/// The Chats list under a chip: the filter narrows first, whatever the grouping, so every list and every count reads the
/// same rows (filter × grouping × pinned × search).
@MainActor
struct ChatListFilterTests {
    nonisolated private static func session(
        _ id: String, cwd: String? = nil, pinned: Bool = false, hoursAgo: Double = 1, title: String? = nil
    ) -> SessionSummary {
        SessionSummary(
            id: id, title: title ?? "Chat \(id)", pinned: pinned, lastActive: testNow.addingTimeInterval(-hoursAgo * 3_600), cwd: cwd
        )
    }

    nonisolated private static func node(
        _ id: String, _ label: String, path: String, count: Int = 0, preview: [SessionSummary] = [], ids: [String] = []
    ) -> ProjectTreeNode {
        ProjectTreeNode(
            id: id, label: label, path: path, sessionCount: count,
            repos: [ProjectTreeRepo(
                id: path, label: label, path: path,
                groups: [ProjectTreeLane(id: "main", label: "main", path: path, isMain: true, isGit: true)]
            )],
            previewSessions: preview, sessionIDs: ids
        )
    }

    /// Atlas (5 chats, its preview carries two idle ones), Docs (1 chat), Empty (stored, no chats) and Home.
    private struct Fixture {
        let rows: [SessionSummary]
        let tree: ProjectTree
        let index: ProjectIndex

        init() {
            rows = [
                ChatListFilterTests.session("a-wait", cwd: "/r/atlas", hoursAgo: 0.1),
                ChatListFilterTests.session("a-run", cwd: "/r/atlas", hoursAgo: 0.2),
                ChatListFilterTests.session("a-idle1", cwd: "/r/atlas", hoursAgo: 0.3),
                ChatListFilterTests.session("a-idle2", cwd: "/r/atlas", hoursAgo: 0.4),
                ChatListFilterTests.session("a-pinwait", cwd: "/r/atlas", pinned: true, hoursAgo: 0.5),
                ChatListFilterTests.session("d-idle", cwd: "/r/docs", hoursAgo: 0.6),
                ChatListFilterTests.session("h-wait", hoursAgo: 0.7),
                ChatListFilterTests.session("h-pinidle", pinned: true, hoursAgo: 0.8),
            ]
            let preview = [rows[2], rows[3]]
            let atlas = ChatListFilterTests.node(
                "p_atlas", "Atlas", path: "/r/atlas", count: 5, preview: preview, ids: rows[0...4].map(\.id)
            )
            let docs = ChatListFilterTests.node("p_docs", "Docs", path: "/r/docs", count: 1, ids: ["d-idle"])
            let empty = ChatListFilterTests.node("p_empty", "Empty", path: "/r/empty")
            let home = ProjectTreeNode(id: ProjectTreeNode.noProjectID, label: "Home", isNoProject: true)
            tree = ProjectTree(projects: [atlas, docs, empty, home])
            index = ProjectIndex(tree)
        }

        func layout(narrowing: StatusNarrowing?, pinned: [SessionSummary]? = nil) -> ProjectLayout {
            ProjectGrouping.layout(
                tree: tree, index: index, rows: rows, pinned: pinned ?? rows.filter(\.pinned), expanded: [], narrowing: narrowing
            )
        }
    }

    private let waiting: Set<String> = ["a-wait", "a-pinwait", "h-wait"]
    private let running: Set<String> = ["a-run"]

    private func narrowing(_ filter: ChatFilter) -> StatusNarrowing? {
        filter.noun.map { noun in
            StatusNarrowing(noun: noun) { row in
                filter.includes(row, isWaiting: waiting.contains(row.id), isRunning: running.contains(row.id))
            }
        }
    }

    private func shown(_ layout: ProjectLayout) -> [String] {
        layout.pinned.map(\.id) + layout.sections.flatMap { $0.rows.map(\.id) }
    }

    // MARK: Project grouping

    @Test func aStatusChipLeavesOnlyMatchingRowsEvenWhereTheTreesPreviewsAndCountsKnowBetter() {
        let fixture = Fixture()
        let layout = fixture.layout(narrowing: narrowing(.waiting))
        #expect(layout.pinned.map(\.id) == ["a-pinwait"])
        #expect(layout.sections.map(\.id) == ["p_atlas", ModelIDs.home], "projects without a match, stored ones too, have no section")
        #expect(layout.sections[0].rows.map(\.id) == ["a-wait"], "Atlas's idle preview rows do not leak in")
        #expect(layout.sections[0].total == 1 && layout.sections[0].hiddenCount == 0, "the header counts rows, not the tree's 5")
        #expect(layout.sections.allSatisfy { $0.noun == "waiting" })
    }

    @Test func theChipsCountIsTheNumberOfRowsTheListShowsInBothGroupings() {
        let fixture = Fixture()
        for filter in [ChatFilter.waiting, .running] {
            let layout = fixture.layout(narrowing: narrowing(filter))
            let expected = fixture.rows.filter { narrowing(filter)?.keep($0) ?? true }.map(\.id)
            #expect(Set(shown(layout)) == Set(expected), "\(filter)")
            #expect(shown(layout).count == expected.count, "no chat twice (a pinned one is not in its project too)")
        }
    }

    @Test func aChipKeepsTheOrderOfTheUnfilteredSections() {
        let fixture = Fixture()
        let all = fixture.layout(narrowing: nil).sections.map(\.id)
        let kept = fixture.layout(narrowing: narrowing(.waiting)).sections.map(\.id)
        #expect(all == ["p_atlas", "p_docs", "p_empty", ModelIDs.home])
        #expect(kept == all.filter(kept.contains))
    }

    @Test func aChipThatMatchesNothingLeavesNoPinnedRowsAndNoSections() {
        let fixture = Fixture()
        let none = StatusNarrowing(noun: "waiting") { _ in false }
        let layout = fixture.layout(narrowing: none)
        #expect(layout.pinned.isEmpty)
        #expect(layout.sections.isEmpty)
    }

    @Test func aMatchingRowThatIsPinnedIsShownOnceUnderPinned() {
        let fixture = Fixture()
        let layout = fixture.layout(narrowing: narrowing(.waiting))
        #expect(layout.sections.flatMap { $0.rows.map(\.id) }.contains("a-pinwait") == false)
        let idle = fixture.layout(narrowing: narrowing(.running))
        #expect(idle.pinned.isEmpty, "a pinned chat that does not match is not kept under Pinned, nor in its project")
        #expect(shown(idle) == ["a-run"])
    }

    @Test func noChipKeepsTheTreesFullPictureWithEmptyProjectsAndPreviews() {
        let fixture = Fixture()
        let layout = fixture.layout(narrowing: nil)
        #expect(layout.sections.map(\.id) == ["p_atlas", "p_docs", "p_empty", ModelIDs.home])
        #expect(layout.sections[0].total == 4, "the tree's 5 chats less the pinned one")
        #expect(layout.sections[0].noun == nil)
        #expect(layout.sections[2].rows.isEmpty && layout.sections[2].total == 0)
    }

    @Test func aShortListUnderAChipShowsEveryMatchNotJustTheNewestThree() {
        var rows = (1...5).map { Self.session("w\($0)", cwd: "/r/atlas", hoursAgo: Double($0)) }
        rows.append(Self.session("idle", cwd: "/r/atlas", hoursAgo: 0.5))
        let tree = ProjectTree(projects: [Self.node("p_atlas", "Atlas", path: "/r/atlas", count: 6, ids: rows.map(\.id))])
        let keepWaiting = StatusNarrowing(noun: "waiting") { $0.id.hasPrefix("w") }
        let layout = ProjectGrouping.layout(
            tree: tree, index: ProjectIndex(tree), rows: rows, pinned: [], expanded: [], narrowing: keepWaiting
        )
        #expect(layout.sections[0].rows.count == 5)
        #expect(layout.sections[0].hiddenCount == 0)
        #expect(layout.sections[0].isExpanded == false)
    }

    @Test func homeIsNotARepositoryAndHasNoBranches() {
        let lane = ProjectTreeLane(id: "x", label: "x", path: "/", isMain: true, isGit: true)
        let home = ProjectTreeNode(
            id: ProjectTreeNode.noProjectID, label: "Home", isNoProject: true,
            repos: [ProjectTreeRepo(id: "/", label: "/", path: "/", groups: [lane])]
        )
        #expect(ProjectHeader(home).branchCount == 0)
    }

    // MARK: Date grouping, project chip, search

    @Test func theSamePredicateNarrowsDateSectionsAndPinnedRowsAlike() {
        let fixture = Fixture()
        let sections = DateGrouping.group(fixture.rows, now: testNow, calendar: .current)
        let kept = ChatFilter.waiting.apply(
            to: sections, waiting: { waiting.contains($0.id) }, running: { running.contains($0.id) }
        )
        let ids = kept.flatMap { $0.sessions.map(\.id) }
        #expect(Set(ids) == waiting)
        #expect(kept.allSatisfy { !$0.sessions.isEmpty })
    }

    @Test func aProjectChipKeepsOneProjectsRowsAndExcludesTheStatusChips() {
        let fixture = Fixture()
        let chip = ChatListFilter(status: .all, projectID: "p_docs")
        let kept = chip.apply(
            to: fixture.rows, waiting: { waiting.contains($0.id) }, running: { running.contains($0.id) },
            inProject: { fixture.index.nodeID(for: $0) == "p_docs" }
        )
        #expect(kept.map(\.id) == ["d-idle"])
        #expect(chip.isOn)
        #expect(ChatListFilter().isOn == false)
    }

    @Test func aSearchUnderAChipNamesTheChipInItsStatusLine() {
        let rows = [Self.session("a"), Self.session("b")]
        #expect(ChatListViewModel.searchStatus(rows: rows, searching: false, filter: "Waiting") == "2 chats · 1 agent · Waiting")
        #expect(ChatListViewModel.searchStatus(rows: rows, searching: true, filter: "Atlas") == "2 chats · 1 agent · Atlas · searching…")
        #expect(ChatListViewModel.searchStatus(rows: rows, searching: false) == "2 chats · 1 agent")
    }

    // MARK: Persistence

    @Test func theChipIsRememberedPerServerAndAGoneProjectIsInert() async {
        let defaults = TestDefaults.make()
        func model(_ server: String, tree: ProjectTree? = nil) -> ProjectsModel {
            let service = FakeProjects()
            if let tree { service.update { $0.tree = tree } }
            return ProjectsModel(service: service, gateway: FakeGateway(), server: server, defaults: defaults, sleep: noSleep)
        }
        let mine = model("https://a.example", tree: Fixture().tree)
        #expect(mine.filter == ChatListFilter())
        mine.filter = ChatListFilter(status: .waiting)
        #expect(model("https://a.example").filter.status == .waiting, "kept across launches")
        #expect(model("https://b.example").filter == ChatListFilter(), "and per server")
        mine.filter = ChatListFilter(projectID: "p_gone")
        await mine.refresh()
        #expect(mine.activeProjectFilter == nil, "a project that is not in the tree is not a chip that is on")
        mine.filter = ChatListFilter(projectID: "p_docs")
        #expect(mine.activeProjectFilter == "p_docs")
    }

    @Test func statusChipsShowOnlyWithEligibleChatsOrWhenSelected() {
        #expect(ChatFilter.chipIsVisible(.all, count: 0, selected: false))
        #expect(!ChatFilter.chipIsVisible(.waiting, count: 0, selected: false))
        #expect(!ChatFilter.chipIsVisible(.running, count: 0, selected: false))
        #expect(ChatFilter.chipIsVisible(.waiting, count: 1, selected: false))
        #expect(ChatFilter.chipIsVisible(.running, count: 3, selected: false))
        #expect(ChatFilter.chipIsVisible(.waiting, count: 0, selected: true))
        #expect(ChatFilter.chipIsVisible(.running, count: 0, selected: true))
    }
}

private enum ModelIDs {
    static let home = ProjectTreeNode.noProjectID
}
