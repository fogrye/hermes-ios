import Foundation
import Testing
@testable import HermesCore

/// Payloads captured from a live Hermes dashboard (an isolated one with real git repos: a main checkout, two linked
/// worktrees, a dirty worktree, a plain folder, two agents).
@Suite("Project models")
struct ProjectModelsTests {
    @Test func theTreeKeepsEveryNodeWithItsLookAndCounts() throws {
        let tree = try Fixture.decode(ProjectTree.self, from: "projects-tree")
        #expect(tree.projects.count == 7)
        #expect(tree.activeID == nil, "the all-agents tree has no single active project")
        #expect(tree.errorCount == 0)

        let atlas = try #require(tree.projects.first { $0.label == "Atlas" })
        #expect(atlas.id == "p_7c5a53ed")
        #expect(atlas.isDeclared)
        #expect(atlas.color == "hsl(210 68% 58%)", "a colour Desktop wrote is kept verbatim")
        #expect(atlas.icon == "rocket")
        #expect(atlas.path == "/private/tmp/hermes-ios/projects-repos/atlas")
        #expect(atlas.sessionCount == 9)
        #expect(atlas.sessionIDs.count == 9)
        #expect(atlas.previewSessions.count == 3, "the newest three")
        #expect(atlas.lastActive != nil)
        #expect(atlas.isGit)

        let lanes = atlas.lanes
        #expect(lanes.map(\.label) == ["main", "atlas-wt-search", "atlas-wt-login"])
        #expect(lanes.first?.isMain == true)
        #expect(lanes.allSatisfy { $0.isGit })
        #expect(lanes.dropFirst().allSatisfy { !$0.isMain && !$0.isKanban && $0.path != nil })
    }

    @Test func homeAndAutoDiscoveredNodesAreTold() throws {
        let tree = try Fixture.decode(ProjectTree.self, from: "projects-tree")
        let home = try #require(tree.home)
        #expect(home.id == ProjectTreeNode.noProjectID)
        #expect(home.label == "Home")
        #expect(home.isNoProject)
        #expect(!home.isDeclared)
        #expect(home.path == nil)
        #expect(home.sessionCount == 2)

        let delta = try #require(tree.projects.first { $0.label == "delta" })
        #expect(delta.isAuto)
        #expect(!delta.isDeclared)
        #expect(delta.id == delta.path, "an auto-discovered repo is identified by its root")

        let plain = try #require(tree.projects.first { $0.label == "projects-srv" })
        #expect(plain.isAuto)
        #expect(!plain.isGit, "a folder that is not a checkout")
    }

    @Test func previewRowsCarryTheirFolderBranchAndAgent() throws {
        let tree = try Fixture.decode(ProjectTree.self, from: "projects-tree")
        let compass = try #require(tree.projects.first { $0.label == "Compass" })
        let profiles = Set(compass.previewSessions.map(\.profile))
        #expect(profiles == [nil, "research"], "one folder, two agents: the profiles' nodes were merged")
        let row = try #require(compass.previewSessions.first)
        #expect(row.cwd == "/private/tmp/hermes-ios/projects-repos/compass")
        #expect(row.gitBranch == "main")
        #expect(row.gitRepoRoot == "/private/tmp/hermes-ios/projects-repos/compass")
        #expect(compass.sessionCount == 3)
        #expect(compass.sessionIDs.count == 1, "the server lists only the first agent's ids for a merged node")
    }

    @Test func aRowThatHasNoFolderHasNone() throws {
        let tree = try Fixture.decode(ProjectTree.self, from: "projects-tree")
        let row = try #require(tree.home?.previewSessions.first)
        #expect(row.cwd == "/Users/me")
        #expect(row.gitBranch == nil)
        #expect(row.gitRepoRoot == nil)
    }

    @Test func theTreeSurvivesAnEncodeDecodeRoundTrip() throws {
        let tree = try Fixture.decode(ProjectTree.self, from: "projects-tree")
        let again = try JSONDecoder().decode(ProjectTree.self, from: JSONEncoder().encode(tree))
        #expect(again == tree)
    }

    @Test func anOlderServerWithoutOptionalFieldsStillDecodes() throws {
        let text = #"{"projects":[{"id":"p_1","label":"Old"}]}"#
        let tree = try JSONDecoder().decode(ProjectTree.self, from: Data(text.utf8))
        let node = try #require(tree.projects.first)
        #expect(node.label == "Old")
        #expect(node.repos.isEmpty && node.previewSessions.isEmpty && node.sessionIDs.isEmpty)
        #expect(node.color == nil && node.icon == nil)
        #expect(!node.isNoProject && !node.isAuto)
    }

    @Test func storedProjectsKeepTheirFoldersAndTheActiveOne() throws {
        let list = try Fixture.decode(ProjectList.self, from: "projects-list")
        #expect(list.projects.map(\.name) == ["Atlas", "Beacon", "Field Notes", "Compass"])
        #expect(list.activeID == "p_7c5a53ed")
        #expect(list.active?.name == "Atlas")

        let atlas = try #require(list.projects.first)
        #expect(atlas.slug == "atlas")
        #expect(atlas.description == "Mapping service")
        #expect(atlas.icon == "rocket")
        #expect(atlas.color == "hsl(210 68% 58%)")
        #expect(atlas.createdAt != nil)
        #expect(atlas.folders.count == 1)
        #expect(atlas.folders[0].isPrimary)
        #expect(atlas.folders[0].label == nil)
        #expect(atlas.workingDirectory == "/private/tmp/hermes-ios/projects-repos/atlas")

        let notes = try #require(list.projects.first { $0.name == "Field Notes" })
        #expect(notes.color == nil, "Desktop leaves a colour unset until one is picked")
        #expect(notes.description == nil)
    }

    @Test func projectsAreScopedPerAgent() throws {
        let research = try Fixture.decode(ProjectList.self, from: "projects-list-research")
        #expect(research.projects.map(\.name) == ["Research Lab"])
        #expect(research.activeID == nil)
        #expect(research.active == nil)
    }

    @Test func anArchivedProjectIsNeverTheActiveOne() {
        let list = ProjectList(projects: [ProjectInfo(id: "a", name: "A", archived: true)], activeID: "a")
        #expect(list.active == nil)
    }

    @Test func worktreesComeMainFirstWithTheirBranches() throws {
        struct Envelope: Decodable { var worktrees: [GitWorktree] }
        let trees = try Fixture.decode(Envelope.self, from: "git-worktrees").worktrees
        #expect(trees.map(\.branch) == ["main", "login-flow", "feature-search"])
        #expect(trees.map(\.isMain) == [true, false, false])
        #expect(trees.allSatisfy { !$0.detached && !$0.locked })
        #expect(trees[1].title == "login-flow")
        #expect(GitWorktree(path: "/x/y", branch: nil, detached: true).title == "Detached")
        #expect(GitWorktree(path: "/x/y").title == "y")
    }

    @Test func branchesSayWhereTheyAreCheckedOut() throws {
        struct Envelope: Decodable { var branches: [GitBranch] }
        let branches = try Fixture.decode(Envelope.self, from: "git-branches").branches
        #expect(branches.map(\.name) == ["feature-search", "login-flow", "main"])
        #expect(branches.allSatisfy { $0.checkedOut })
        #expect(branches.first { $0.name == "main" }?.isDefault == true)
        #expect(branches[0].worktreePath == "/private/tmp/hermes-ios/projects-repos/atlas-wt-search")
        #expect(branches.allSatisfy { !$0.isRemote })
    }

    @Test func statusTellsADirtyCheckoutFromAClean() throws {
        let dirty = try Fixture.decode(GitStatus.self, from: "git-status-dirty")
        #expect(dirty.isDirty)
        #expect(dirty.branch == "dirty-work")
        #expect(dirty.untracked == 1)
        let clean = try Fixture.decode(GitStatus.self, from: "git-status-clean")
        #expect(!clean.isDirty)
        #expect(clean.branch == "login-flow")
    }

    @Test func discoveredReposCountTheirChats() throws {
        struct Envelope: Decodable { var repos: [DiscoveredRepo] }
        let repos = try Fixture.decode(Envelope.self, from: "projects-discover").repos
        #expect(repos.count == 4)
        let atlas = try #require(repos.first { $0.label == "atlas" })
        #expect(atlas.sessions == 9)
        #expect(atlas.root == "/private/tmp/hermes-ios/projects-repos/atlas")
        #expect(atlas.lastActive != nil)
    }

    @Test func listRowsAreDecodedWithTheirWorkingFolder() throws {
        struct Envelope: Decodable { var sessions: [SessionSummary] }
        let rows = try Fixture.decode(Envelope.self, from: "profiles-sessions-rows").sessions
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.cwd != nil })
        let research = try #require(rows.first { $0.profile == "research" })
        #expect(research.gitBranch == "main")
        #expect(research.gitRepoRoot?.hasSuffix("/compass") == true)
    }

    @Test func aSessionRowSurvivesAnEncodeDecodeRoundTrip() throws {
        let row = SessionSummary(
            id: "s1", title: "T", preview: "p", pinned: true, unread: true, isActive: true, messageCount: 4, model: "m",
            source: "gui", profile: "research", isDefaultProfile: false, startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastActive: Date(timeIntervalSince1970: 1_700_000_100), forkParentID: "p0", cwd: "/a", gitBranch: "b", gitRepoRoot: "/a"
        )
        let again = try JSONDecoder().decode(SessionSummary.self, from: JSONEncoder().encode(row))
        #expect(again == row)
    }

    // MARK: Edit diffing

    @Test func savingWithoutTouchingAnythingSendsNothing() throws {
        let atlas = try #require(Fixture.decode(ProjectList.self, from: "projects-list").projects.first)
        let changes = ProjectChanges.diff(
            from: atlas, name: atlas.name, description: atlas.description ?? "", color: atlas.color, icon: atlas.icon
        )
        #expect(changes.isEmpty)
    }

    @Test func aRenameSendsOnlyTheName() throws {
        let atlas = try #require(Fixture.decode(ProjectList.self, from: "projects-list").projects.first)
        let changes = ProjectChanges.diff(
            from: atlas, name: "  Atlas 2 ", description: "Mapping service", color: atlas.color, icon: atlas.icon
        )
        #expect(changes == ProjectChanges(name: "Atlas 2"))
        #expect(changes.color == nil && changes.icon == nil, "Desktop's hsl() colour and codicon are never overwritten")
    }

    @Test func aNewColourReplacesAndClearingSendsAnEmptyString() throws {
        let atlas = try #require(Fixture.decode(ProjectList.self, from: "projects-list").projects.first)
        let picked = ProjectChanges.diff(from: atlas, name: atlas.name, description: "Mapping service", color: "#FF8800", icon: atlas.icon)
        #expect(picked == ProjectChanges(color: "#FF8800"))
        let cleared = ProjectChanges.diff(from: atlas, name: atlas.name, description: "Mapping service", color: nil, icon: nil)
        #expect(cleared == ProjectChanges(color: "", icon: ""))
    }

    @Test func anEmptyNameIsNotASave() throws {
        let atlas = try #require(Fixture.decode(ProjectList.self, from: "projects-list").projects.first)
        let changes = ProjectChanges.diff(from: atlas, name: "   ", description: "Mapping service", color: atlas.color, icon: atlas.icon)
        #expect(changes.name == nil)
    }

    @Test func clearingTheDescriptionIsAChange() throws {
        let atlas = try #require(Fixture.decode(ProjectList.self, from: "projects-list").projects.first)
        let changes = ProjectChanges.diff(from: atlas, name: atlas.name, description: "", color: atlas.color, icon: atlas.icon)
        #expect(changes == ProjectChanges(description: ""))
    }

    // MARK: Paths

    @Test func pathKeysIgnoreSymlinkedTmpAndTrailingSlashes() {
        #expect(ProjectPath.key("/private/tmp/x/") == "/tmp/x")
        #expect(ProjectPath.key("/tmp/x") == "/tmp/x")
        #expect(ProjectPath.contains(folder: "/tmp/repo", path: "/private/tmp/repo/sub/dir"))
        #expect(ProjectPath.contains(folder: "/tmp/repo", path: "/tmp/repo"))
        #expect(!ProjectPath.contains(folder: "/tmp/repo", path: "/tmp/repo-wt"), "a sibling with the same prefix is not inside")
        #expect(ProjectPath.lastComponent("/a/b/c/") == "c")
        #expect(ProjectPath.lastComponent("C:\\work\\app") == "app")
    }

    // MARK: Failures

    @Test func serverFailuresAreToldApart() {
        #expect(ProjectFailure(GatewayError.rpc(code: 5063, message: "folder already belongs to project Atlas: /x")) == .folderTaken("folder already belongs to project Atlas: /x"))
        #expect(ProjectFailure(GatewayError.rpc(code: 5062, message: "no such project")) == .gone)
        #expect(ProjectFailure(GatewayError.rpc(code: 4007, message: "session not found")) == .gone)
        #expect(ProjectFailure(GatewayError.rpc(code: 4017, message: "working directory does not exist: /x")) == .missingFolder("working directory does not exist: /x"))
        #expect(ProjectFailure(GatewayError.rpc(code: 4023, message: "session busy")) == .busy)
        #expect(ProjectFailure(GatewayError.rpc(code: 4000, message: "the parent must be attached first")) == .needsAttach)
        #expect(ProjectFailure(GatewayError.rpc(code: 5063, message: "name required")) == .other("name required"))
        let dirty = DashboardError.http(
            status: 400, detail: "fatal: '/x' contains modified or untracked files, use --force to delete it"
        )
        #expect(ProjectFailure(dirty) == .dirtyCheckout)
        #expect(ProjectFailure(DashboardError.http(status: 400, detail: "not a git repository")) == .other("not a git repository"))
    }
}
