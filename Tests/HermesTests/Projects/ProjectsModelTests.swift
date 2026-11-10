import Foundation
import HermesCore
import Testing
import UIKit
@testable import Hermes

/// Grouping, the shared-folder path rule, Run In's folder, moving a chat and the cached-tree first paint.
@MainActor
struct ProjectsModelTests {
    // MARK: Fixtures

    private static func lane(_ id: String, _ path: String, main: Bool = false, git: Bool = true) -> ProjectTreeLane {
        ProjectTreeLane(id: id, label: id, path: path, isMain: main, isGit: git)
    }

    private static func session(
        _ id: String, cwd: String? = nil, root: String? = nil, pinned: Bool = false, hoursAgo: Double = 1, profile: String? = nil
    ) -> SessionSummary {
        SessionSummary(
            id: id, title: "Chat \(id)", pinned: pinned, profile: profile, lastActive: testNow.addingTimeInterval(-hoursAgo * 3_600),
            cwd: cwd, gitRepoRoot: root
        )
    }

    private static let docsWorkspace = ChatWorkspace(
        cwd: "/r/docs", projectID: "p_2", projectName: "Docs", color: nil, icon: nil, branch: nil, isGit: false
    )

    /// Atlas (stored, a git repo with a linked worktree), Docs (stored, a plain folder), an auto-discovered repo inside Atlas's
    /// folder tree's neighbour, and Home.
    private static func tree(atlasIDs: [String] = [], atlasPreview: [SessionSummary] = [], atlasCount: Int = 0) -> ProjectTree {
        let atlas = ProjectTreeNode(
            id: "p_1", label: "Atlas", path: "/r/atlas", color: "hsl(210 68% 58%)", icon: "rocket", sessionCount: atlasCount,
            repos: [ProjectTreeRepo(
                id: "/r/atlas", label: "atlas", path: "/r/atlas",
                groups: [lane("main", "/r/atlas", main: true), lane("login", "/r/atlas-wt")]
            )],
            previewSessions: atlasPreview, sessionIDs: atlasIDs
        )
        let docs = ProjectTreeNode(
            id: "p_2", label: "Docs", path: "/r/docs",
            repos: [ProjectTreeRepo(
                id: "/r/docs", label: "docs", path: "/r/docs", groups: [lane("docs", "/r/docs", main: true, git: false)]
            )]
        )
        let auto = ProjectTreeNode(
            id: "/r/auto", label: "auto", path: "/r/auto", isAuto: true,
            repos: [ProjectTreeRepo(id: "/r/auto", label: "auto", path: "/r/auto", groups: [lane("main", "/r/auto", main: true)])]
        )
        let home = ProjectTreeNode(id: ProjectTreeNode.noProjectID, label: "Home", isNoProject: true)
        return ProjectTree(projects: [atlas, docs, auto, home])
    }

    private struct Harness {
        let model: ProjectsModel
        let service: FakeProjects
        let gateway: FakeGateway
    }

    private func makeHarness(
        tree: ProjectTree? = nil, lists: [String: ProjectList] = [:], persistence: ListSnapshotPersistence<ProjectsSnapshot>? = nil
    ) -> Harness {
        let service = FakeProjects()
        service.update {
            if let tree { $0.tree = tree }
            $0.lists = lists
        }
        let gateway = FakeGateway()
        let model = ProjectsModel(
            service: service, gateway: gateway, server: "https://test.example", defaults: TestDefaults.make(),
            persistence: persistence, sleep: noSleep, now: { testNow }
        )
        return Harness(model: model, service: service, gateway: gateway)
    }

    private func loaded(_ tree: ProjectTree, lists: [String: ProjectList] = [:]) async -> Harness {
        let h = makeHarness(tree: tree, lists: lists)
        await h.model.refresh()
        return h
    }

    private func sections(_ layout: ProjectLayout?) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: (layout?.sections ?? []).map { ($0.id, $0.rows.map(\.id)) })
    }

    // MARK: Grouping

    @Test func aChatTheTreeNamesLandsInItsProjectAndPinnedChatsStayPinned() async {
        let rows = [Self.session("a1", cwd: "/r/atlas"), Self.session("p", cwd: "/r/atlas", pinned: true), Self.session("h")]
        let pinned = [rows[1]]
        let h = await loaded(Self.tree(atlasIDs: ["a1", "p"], atlasCount: 2))
        let layout = h.model.layout(rows: rows, pinned: pinned)
        #expect(layout?.pinned.map(\.id) == ["p"])
        #expect(sections(layout)["p_1"] == ["a1"])
        #expect(sections(layout)[ProjectTreeNode.noProjectID] == ["h"], "a chat nobody claims is Home's")
    }

    @Test func aCollapsedProjectShowsItsNewestThreeAndShowAllOpensTheRest() async {
        let rows = (1...5).map { Self.session("c\($0)", cwd: "/r/atlas", hoursAgo: Double($0)) }
        let h = await loaded(Self.tree(atlasIDs: rows.map(\.id), atlasCount: 5))
        var layout = h.model.layout(rows: rows, pinned: [])
        var atlas = layout?.sections.first { $0.id == "p_1" }
        #expect(atlas?.rows.map(\.id) == ["c1", "c2", "c3"])
        #expect(atlas?.total == 5)
        #expect(atlas?.hiddenCount == 2)
        h.model.toggleExpanded("p_1")
        layout = h.model.layout(rows: rows, pinned: [])
        atlas = layout?.sections.first { $0.id == "p_1" }
        #expect(atlas?.rows.map(\.id) == ["c1", "c2", "c3", "c4", "c5"])
        #expect(atlas?.hiddenCount == 0)
        h.model.toggleExpanded("p_1")
        #expect(h.model.layout(rows: rows, pinned: [])?.sections.first { $0.id == "p_1" }?.rows.count == 3)
    }

    @Test func theTreesPreviewRowsFillWhatTheLoadedPageDoesNotHold() async {
        let old = Self.session("old", cwd: "/r/atlas", hoursAgo: 900)
        let h = await loaded(Self.tree(atlasIDs: ["old"], atlasPreview: [old], atlasCount: 1))
        #expect(sections(h.model.layout(rows: [], pinned: []))["p_1"] == ["old"])
    }

    @Test func aProjectWithoutChatsStaysButAnAutoRepoAndAnEmptyHomeGo() async {
        let h = await loaded(Self.tree())
        let ids = h.model.layout(rows: [], pinned: [])?.sections.map(\.id)
        #expect(ids == ["p_1", "p_2"], "stored projects stay; the empty auto repo and an empty Home do not")
    }

    @Test func noTreeNoGrouping() {
        let h = makeHarness()
        #expect(h.model.layout(rows: [Self.session("a")], pinned: []) == nil)
    }

    @Test func theGroupingChoiceIsRememberedPerServer() {
        let defaults = TestDefaults.make()
        func model(_ server: String) -> ProjectsModel {
            ProjectsModel(service: FakeProjects(), gateway: FakeGateway(), server: server, defaults: defaults, sleep: noSleep)
        }
        let mine = model("https://a.example")
        #expect(mine.grouping == .date)
        mine.grouping = .project
        #expect(model("https://a.example").grouping == .project)
        #expect(model("https://b.example").grouping == .date, "another server keeps its own choice")
    }

    @Test func aChoiceMadeBeforeItWasPerServerMovesToTheFirstServerThatAsks() {
        let defaults = TestDefaults.make()
        defaults.set("project", forKey: ProjectsModel.legacyGroupingKey)
        func model(_ server: String) -> ProjectsModel {
            ProjectsModel(service: FakeProjects(), gateway: FakeGateway(), server: server, defaults: defaults, sleep: noSleep)
        }
        #expect(model("https://a.example").grouping == .project, "the old choice is not lost")
        #expect(defaults.string(forKey: ProjectsModel.legacyGroupingKey) == nil, "and is moved, not shared")
        #expect(model("https://b.example").grouping == .date)
        #expect(model("https://a.example").grouping == .project)
    }

    // MARK: The shared-folder path rule

    @Test func aChatTheTreeDoesNotListIsPlacedByItsFolder() async {
        // The server lists only the first agent's chats of a folder two agents share; the second agent's chat is by path.
        let rows = [
            Self.session("own", cwd: "/r/atlas/Sources"),
            Self.session("other-agent", cwd: "/r/atlas", profile: "research"),
            Self.session("worktree", cwd: "/r/atlas-wt/Sources", root: "/r/atlas-wt"),
            Self.session("docs", cwd: "/r/docs/guide"),
            Self.session("elsewhere", cwd: "/tmp/scratch"),
            Self.session("nowhere"),
        ]
        let h = await loaded(Self.tree(atlasIDs: ["own"], atlasCount: 3))
        let grouped = sections(h.model.layout(rows: rows, pinned: []))
        #expect(Set(grouped["p_1"] ?? []) == ["own", "other-agent", "worktree"])
        #expect(grouped["p_2"] == ["docs"])
        #expect(Set(grouped[ProjectTreeNode.noProjectID] ?? []) == ["elsewhere", "nowhere"])
    }

    @Test func aStoredProjectBeatsAnAutoDiscoveredRepoAndTheLongestFolderWins() {
        let outer = ProjectTreeNode(id: "p_out", label: "Outer", path: "/w", repos: [])
        let inner = ProjectTreeNode(id: "p_in", label: "Inner", path: "/w/app", repos: [])
        let auto = ProjectTreeNode(id: "/w/app/pkg", label: "pkg", path: "/w/app/pkg", isAuto: true)
        let index = ProjectIndex(ProjectTree(projects: [outer, inner, auto]))
        #expect(index.nodeID(forFolders: ["/w/app/pkg/src"]) == "p_in", "the stored project holds it, though an auto repo is nearer")
        #expect(index.nodeID(forFolders: ["/w/other"]) == "p_out")
        #expect(index.nodeID(forFolders: ["/w/application"]) == "p_out", "a sibling folder is not inside /w/app")
        #expect(index.nodeID(forFolders: ["/x"]) == nil)
    }

    @Test func aMacsPrivatePrefixIsTheSameFolder() async {
        let h = await loaded(Self.tree())
        let layout = h.model.layout(rows: [Self.session("a", cwd: "/private/r/docs")], pinned: [])
        #expect(layout?.sections.first { $0.id == "p_2" }?.rows.count == 1)
    }

    // MARK: Run In

    @Test func newChatStartsInTheActiveProjectsPrimaryFolder() async {
        let atlas = ProjectInfo(
            id: "p_1", name: "Atlas", icon: "rocket", color: "hsl(210 68% 58%)", primaryPath: "/r/atlas",
            folders: [ProjectFolder(path: "/r/docs"), ProjectFolder(path: "/r/atlas", isPrimary: true)]
        )
        let h = await loaded(Self.tree(), lists: ["": ProjectList(projects: [atlas], activeID: "p_1")])
        let workspace = h.model.activeWorkspace(forProfile: nil)
        #expect(workspace?.cwd == "/r/atlas")
        #expect(workspace?.projectID == "p_1")
        #expect(workspace?.branch == "main", "the main lane's branch is the chip's first frame")
        #expect(workspace?.isGit == true)
        guard case let .newChat(profile, _, target) = h.model.newChatTarget(profile: nil) else {
            Issue.record("not a new chat")
            return
        }
        #expect(profile == nil)
        #expect(target?.cwd == "/r/atlas")
        #expect(h.model.hasProjects(forProfile: nil))
    }

    @Test func noActiveProjectMeansTheHostDecides() async {
        let atlas = ProjectInfo(id: "p_1", name: "Atlas", primaryPath: "/r/atlas")
        let h = await loaded(Self.tree(), lists: ["": ProjectList(projects: [atlas])])
        #expect(h.model.activeWorkspace(forProfile: nil) == nil)
        guard case let .newChat(_, _, target) = h.model.newChatTarget(profile: nil) else {
            Issue.record("not a new chat")
            return
        }
        #expect(target == nil)
    }

    @Test func anArchivedActiveProjectIsNotWhereChatsStart() async {
        let atlas = ProjectInfo(id: "p_1", name: "Atlas", primaryPath: "/r/atlas", archived: true)
        let h = await loaded(Self.tree(), lists: ["": ProjectList(projects: [atlas], activeID: "p_1")])
        #expect(h.model.activeWorkspace(forProfile: nil) == nil)
        #expect(!h.model.hasProjects(forProfile: nil))
    }

    @Test func aWorktreeCheckoutRunsInItsOwnFolderWithItsBranch() async {
        let atlas = ProjectInfo(
            id: "p_1", name: "Atlas", primaryPath: "/r/atlas", folders: [ProjectFolder(path: "/r/atlas", isPrimary: true)]
        )
        let h = await loaded(Self.tree())
        let workspace = h.model.workspace(of: atlas, folder: "/r/atlas-wt", branch: "login")
        #expect(workspace?.cwd == "/r/atlas-wt")
        #expect(workspace?.branch == "login")
        let other = h.model.workspace(of: atlas, folder: "/r/atlas-wt")
        #expect(other?.branch == nil, "a checkout of unknown branch shows no branch rather than the main lane's")
    }

    @Test func makeDefaultCallsSetActiveAndRollsBackOnFailure() async {
        let list = ProjectList(projects: [ProjectInfo(id: "p_1", name: "Atlas", primaryPath: "/r/atlas")])
        let h = await loaded(Self.tree(), lists: ["": list])
        await h.model.setActive("p_1", profile: nil)
        #expect(h.model.lists[""]?.activeID == "p_1")
        #expect(h.service.calls.contains("setActiveProject(p_1,)"))
        h.service.update { $0.writeError = GatewayError.rpc(code: 5000, message: "nope") }
        await h.model.setActive(nil, profile: nil)
        #expect(h.model.lists[""]?.activeID == "p_1", "a refused change puts the old default back")
        #expect(h.model.toast != nil)
    }

    // MARK: Moving a chat

    @Test func movingAChatCallsTheServerAndMovesItsRowAtOnce() async {
        let chat = Self.session("c1", cwd: "/tmp/scratch")
        let h = await loaded(Self.tree(atlasCount: 0))
        #expect(sections(h.model.layout(rows: [chat], pinned: []))[ProjectTreeNode.noProjectID] == ["c1"])
        h.service.update { $0.moveResults = [.success(WorkspaceMove(cwd: "/r/docs", branch: nil, gitRepoRoot: nil))] }
        var moved: (SessionSummary, WorkspaceMove)?
        h.model.onSessionMoved = { moved = ($0, $1) }
        let workspace = Self.docsWorkspace
        let result = await h.model.move(chat, to: workspace)
        #expect(result?.cwd == "/r/docs")
        #expect(h.service.state.withLock { $0.moves.map(\.cwd) } == ["/r/docs"])
        #expect(moved?.0.id == "c1")
        #expect(moved?.1.cwd == "/r/docs")
        #expect(sections(h.model.layout(rows: [chat], pinned: []))["p_2"] == ["c1"], "placed before the tree catches up")
        #expect(sections(h.model.layout(rows: [chat], pinned: []))[ProjectTreeNode.noProjectID] == nil, "Home is empty now")
    }

    @Test func aBusyChatIsNotMovedAndTheReasonIsShown() async {
        let h = await loaded(Self.tree())
        h.service.update { $0.moveResults = [.failure(GatewayError.rpc(code: 4023, message: "session busy"))] }
        let chat = Self.session("c1", cwd: "/tmp/scratch")
        let workspace = Self.docsWorkspace
        let result = await h.model.move(chat, to: workspace)
        #expect(result == nil)
        #expect(h.model.toast?.text.contains("working") == true)
        #expect(sections(h.model.layout(rows: [chat], pinned: []))[ProjectTreeNode.noProjectID] == ["c1"], "the row stays")
    }

    @Test func aChatThatMustBeAttachedFirstIsAttachedAndAskedAgain() async {
        let h = await loaded(Self.tree())
        h.service.update {
            $0.moveResults = [
                .failure(GatewayError.rpc(code: 4000, message: "the parent must be attached first")),
                .success(WorkspaceMove(cwd: "/r/docs")),
            ]
        }
        let chat = Self.session("c1", cwd: "/tmp/scratch")
        let workspace = Self.docsWorkspace
        let result = await h.model.move(chat, to: workspace)
        #expect(result?.cwd == "/r/docs")
        #expect(h.gateway.calls.contains("resume(c1)"))
        #expect(h.service.state.withLock { $0.moves.count } == 2)
    }

    // MARK: First paint from the cache

    @Test func theCachedTreeGroupsTheListInTheVeryFirstFrame() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-projects-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = ListSnapshotPersistence<ProjectsSnapshot>(name: "Projects", server: "https://test.example", directory: directory)
        let list = ProjectList(projects: [ProjectInfo(id: "p_1", name: "Atlas", primaryPath: "/r/atlas")], activeID: "p_1")
        await persistence.save(ProjectsSnapshot(tree: Self.tree(atlasIDs: ["a1"], atlasCount: 1), lists: ["": list])).value

        let h = makeHarness(persistence: persistence)
        // Nothing has been asked of the server: this is what the first frame draws.
        #expect(h.service.calls.isEmpty)
        let chat = Self.session("a1", cwd: "/r/atlas")
        #expect(sections(h.model.layout(rows: [chat], pinned: []))["p_1"] == ["a1"])
        #expect(h.model.activeWorkspace(forProfile: nil)?.cwd == "/r/atlas", "Run In's default is known too")
        let info = h.model.workspaceInfo(for: chat)
        #expect(info?.name == "Atlas", "so is the chat header chip")

        // The server's answer replaces it in place.
        h.service.update { $0.tree = Self.tree(atlasIDs: ["a1"], atlasCount: 1); $0.lists = ["": list] }
        await h.model.refresh()
        #expect(sections(h.model.layout(rows: [chat], pinned: []))["p_1"] == ["a1"])
    }

    @Test func theTreeIsSavedForTheNextLaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-projects-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = ListSnapshotPersistence<ProjectsSnapshot>(name: "Projects", server: "https://test.example", directory: directory)
        let h = makeHarness(tree: Self.tree(atlasIDs: ["a1"], atlasCount: 1), persistence: persistence)
        await h.model.refresh()
        await persistence.cache.settled()
        #expect(persistence.load()?.tree?.projects.map(\.id) == ["p_1", "p_2", "/r/auto", ProjectTreeNode.noProjectID])
    }

    @Test func aHostWithoutAProjectTreeWithdrawsGrouping() async {
        let h = makeHarness()
        h.service.update { $0.treeError = DashboardError.notFound }
        await h.model.refresh()
        #expect(!h.model.isSupported)
    }

    // MARK: Look

    @Test func everyMappedGlyphIsASymbolInThisSDK() {
        for glyph in ProjectAppearance.glyphs {
            #expect(UIImage(systemName: glyph.symbol) != nil, "\(glyph.name) → \(glyph.symbol)")
        }
        for symbol in ["house", "arrow.triangle.branch", "folder", "folder.fill", "star", "star.slash"] {
            #expect(UIImage(systemName: symbol) != nil, Comment(rawValue: symbol))
        }
    }

    @Test func swatchesAreDesktopsHslStrings() {
        #expect(ProjectAppearance.swatchHues.count == 12)
        #expect(ProjectAppearance.swatchCSS(hue: 210) == "hsl(210 68% 58%)")
    }
}
