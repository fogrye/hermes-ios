import Foundation
import HermesCore
import Testing
@testable import Hermes

/// New / Edit Project (only what changed is saved), archive, restore, delete, worktrees and repository discovery.
@MainActor
struct ProjectsManagerTests {
    private struct Harness {
        let manager: ProjectsManager
        let model: ProjectsModel
        let service: FakeProjects
    }

    private static let atlas = ProjectInfo(
        id: "p_1", slug: "atlas", name: "Atlas", description: "Mapping", icon: "rocket", color: "hsl(210 68% 58%)",
        primaryPath: "/r/atlas",
        folders: [ProjectFolder(path: "/r/atlas", isPrimary: true), ProjectFolder(path: "/r/docs")]
    )

    private func makeHarness(projects: [ProjectInfo] = [], activeID: String? = nil) -> Harness {
        let service = FakeProjects()
        service.update { $0.lists = ["": ProjectList(projects: projects, activeID: activeID)] }
        let model = ProjectsModel(
            service: service, gateway: FakeGateway(), server: "https://test.example", defaults: TestDefaults.make(), sleep: noSleep
        )
        return Harness(manager: ProjectsManager(projects: model), model: model, service: service)
    }

    private func loaded(_ projects: [ProjectInfo] = [Self.atlas], activeID: String? = nil) async -> Harness {
        let h = makeHarness(projects: projects, activeID: activeID)
        await h.model.refresh()
        return h
    }

    private func ref(_ h: Harness, _ id: String = "p_1") -> ProjectsModel.ProjectRef {
        h.manager.ref(forProjectID: id)!
    }

    // MARK: The form

    @Test func theFirstFolderIsThePrimaryAndRemovingItPromotesTheNext() {
        var draft = ProjectDraft()
        let first = draft.addFolder("/r/a")
        let second = draft.addFolder("  /r/b ")
        let repeated = draft.addFolder("/r/b/")
        let blank = draft.addFolder("   ")
        #expect(first && second && !repeated && !blank, "a repeated or blank folder is refused")
        #expect(draft.folders.map(\.path) == ["/r/a", "/r/b"])
        #expect(draft.primaryPath == "/r/a")
        draft.setPrimary("/r/b")
        #expect(draft.primaryPath == "/r/b")
        draft.removeFolder("/r/b")
        #expect(draft.primaryPath == "/r/a")
        #expect(draft.folders.map(\.isPrimary) == [true])
    }

    @Test func aDraftOfAStoredProjectKeepsItsLookAndFolders() {
        let draft = ProjectDraft(ProjectsModel.ProjectRef(project: Self.atlas, profile: nil))
        #expect(draft.name == "Atlas")
        #expect(draft.description == "Mapping")
        #expect(draft.color == "hsl(210 68% 58%)")
        #expect(draft.icon == "rocket")
        #expect(draft.folders == [.init(path: "/r/atlas", isPrimary: true), .init(path: "/r/docs", isPrimary: false)])
    }

    // MARK: New project

    @Test func aNewProjectIsWrittenWithDesktopsSwatchAndGlyphNames() async {
        let h = await loaded([])
        var draft = ProjectDraft(name: "  Orbit ")
        draft.addFolder("/r/orbit")
        draft.addFolder("/r/orbit-docs")
        draft.setPrimary("/r/orbit-docs")
        draft.description = " Satellites "
        draft.color = ProjectAppearance.swatchCSS(hue: 150)
        draft.icon = "telescope"
        let project = await h.manager.create(draft)
        let sent = h.service.state.withLock { $0.created.first?.project }
        #expect(sent?.name == "Orbit")
        #expect(sent?.folders == ["/r/orbit", "/r/orbit-docs"])
        #expect(sent?.primaryPath == "/r/orbit-docs")
        #expect(sent?.description == "Satellites")
        #expect(sent?.color == "hsl(150 68% 58%)")
        #expect(sent?.icon == "telescope")
        #expect(sent?.activate == false)
        #expect(project?.name == "Orbit")
        #expect(h.manager.entries(archived: false).map(\.ref.project.name) == ["Orbit"], "the screen has it at once")
    }

    @Test func aNewProjectNeedsANameAndAFolderTheHostHasNotGivenAway() async {
        let h = await loaded([])
        #expect(await h.manager.create(ProjectDraft(name: "  ")) == nil)
        #expect(h.service.calls(prefix: "createProject").isEmpty)
        h.service.update { $0.writeError = GatewayError.rpc(code: 5063, message: "folder already belongs to project Atlas: /r/a") }
        let draft = ProjectDraft(folder: "/r/a", name: "Again")
        #expect(await h.manager.create(draft) == nil)
        #expect(h.model.toast?.text == "That folder already belongs to another project.")
        #expect(h.manager.entries(archived: false).isEmpty)
    }

    // MARK: Edit

    @Test func renamingSendsTheNameAndNothingElse() async {
        let h = await loaded()
        var draft = ProjectDraft(ref(h))
        draft.name = "Atlas 2"
        await h.manager.save(ref(h), draft: draft)
        let updates = h.service.state.withLock { $0.updates }
        #expect(updates.count == 1)
        #expect(updates.first?.changes == ProjectChanges(name: "Atlas 2"))
        #expect(!h.service.calls.contains { $0.hasPrefix("addProjectFolder") || $0.hasPrefix("removeProjectFolder") })
        #expect(h.manager.entries(archived: false).first?.ref.project.name == "Atlas 2")
    }

    @Test func savingWithoutChangesSendsNothing() async {
        let h = await loaded()
        let before = h.service.calls
        let saved = await h.manager.save(ref(h), draft: ProjectDraft(ref(h)))
        #expect(saved?.name == "Atlas")
        #expect(h.service.calls == before)
    }

    @Test func aColourDesktopWroteSurvivesAnEditThatDidNotTouchIt() async {
        var project = Self.atlas
        project.color = "hsl(7 41% 33%)"
        project.icon = "some-new-codicon"
        let h = await loaded([project])
        var draft = ProjectDraft(ref(h))
        draft.description = "Changed"
        await h.manager.save(ref(h), draft: draft)
        let changes = h.service.state.withLock { $0.updates.first?.changes }
        #expect(changes == ProjectChanges(description: "Changed"))
        #expect(h.manager.entries(archived: false).first?.ref.project.color == "hsl(7 41% 33%)")
    }

    @Test func clearingTheLookSendsEmptyStrings() async {
        let h = await loaded()
        var draft = ProjectDraft(ref(h))
        draft.color = nil
        draft.icon = nil
        draft.description = ""
        await h.manager.save(ref(h), draft: draft)
        let changes = h.service.state.withLock { $0.updates.first?.changes }
        #expect(changes == ProjectChanges(description: "", color: "", icon: ""))
        let stored = h.manager.entries(archived: false).first?.ref.project
        #expect(stored?.color == nil && stored?.icon == nil && stored?.description == nil)
    }

    @Test func foldersAreAddedThenThePrimaryMovedThenTheOldOnesRemoved() async {
        let h = await loaded()
        var draft = ProjectDraft(ref(h))
        draft.addFolder("/r/new")
        draft.setPrimary("/r/new")
        draft.removeFolder("/r/atlas")
        await h.manager.save(ref(h), draft: draft)
        let calls = h.service.calls.filter { $0.contains("Folder") || $0.hasPrefix("updateProject") }
        #expect(calls == ["addProjectFolder(p_1,/r/new,false)", "setPrimaryFolder(p_1,/r/new)", "removeProjectFolder(p_1,/r/atlas)"])
        let stored = h.manager.entries(archived: false).first?.ref.project
        #expect(stored?.folders.map(\.path) == ["/r/docs", "/r/new"])
        #expect(stored?.workingDirectory == "/r/new")
    }

    @Test func aRefusedSaveSaysWhyAndKeepsTheStoredProject() async {
        let h = await loaded()
        var draft = ProjectDraft(ref(h))
        draft.addFolder("/r/taken")
        h.service.update { $0.writeError = GatewayError.rpc(code: 5063, message: "folder already belongs to project Docs: /r/taken") }
        #expect(await h.manager.save(ref(h), draft: draft) == nil)
        #expect(h.model.toast?.text == "That folder already belongs to another project.")
        #expect(h.manager.entries(archived: false).first?.ref.project.folders.map(\.path) == ["/r/atlas", "/r/docs"])
    }

    // MARK: Archive and delete

    @Test func archivingMovesTheProjectToTheArchivedListAndRestoringBringsItBack() async {
        let h = await loaded([Self.atlas], activeID: "p_1")
        #expect(await h.manager.setArchived(ref(h), archived: true))
        #expect(h.manager.entries(archived: false).isEmpty)
        #expect(h.manager.entries(archived: true).map(\.id) == ["p_1"])
        #expect(await h.manager.setArchived(ref(h), archived: false))
        #expect(h.manager.entries(archived: false).map(\.id) == ["p_1"])
        #expect(h.service.calls.filter { $0.hasPrefix("archiveProject") } == ["archiveProject(p_1,false)", "archiveProject(p_1,true)"])
    }

    @Test func deletingRemovesOnlyTheRegistryEntry() async {
        let h = await loaded([Self.atlas], activeID: "p_1")
        #expect(await h.manager.delete(ref(h)))
        #expect(h.manager.entries(archived: false).isEmpty)
        #expect(h.model.lists[""]?.activeID == nil, "the default went with it")
        #expect(h.service.calls.contains("deleteProject(p_1)"))
        #expect(h.service.calls.allSatisfy { !$0.contains("removeWorktree") && !$0.contains("Folder") }, "folders are untouched")
    }

    @Test func aProjectAnotherDeviceDeletedReportsItsAbsence() async {
        let h = await loaded()
        let stale = ref(h)
        h.service.update { $0.lists[""]?.projects = [] }
        #expect(await h.manager.delete(stale) == false)
        #expect(h.model.toast?.text == "That no longer exists. It may have been changed on another device.")
    }

    // MARK: Rows

    @Test func rowsCarryTheDefaultFlagAndTheChatCountFromTheTree() async {
        let node = ProjectTreeNode(id: "p_1", label: "Atlas", path: "/r/atlas", sessionCount: 7)
        let h = makeHarness(projects: [Self.atlas], activeID: "p_1")
        h.service.update { $0.tree = ProjectTree(projects: [node]) }
        await h.model.refresh()
        let entry = h.manager.entries(archived: false).first
        #expect(entry?.isDefault == true)
        #expect(entry?.chatCount == 7)
    }

    // MARK: Worktrees

    @Test func aWorktreeIsAddedForANewBranchAndTheListFollows() async {
        let h = await loaded()
        let checkouts = ProjectCheckouts(projects: h.model, repoPath: "/r/atlas")
        h.service.update {
            $0.worktrees["/r/atlas"] = [GitWorktree(path: "/r/atlas", branch: "main", isMain: true)]
            $0.addWorktreeResult = .success(AddedWorktree(path: "/r/atlas-wt", branch: "login"))
        }
        await checkouts.load()
        h.service.update {
            $0.worktrees["/r/atlas"]?.append(GitWorktree(path: "/r/atlas-wt", branch: "login"))
        }
        let added = await checkouts.add(.newBranch(name: "login", base: "main"))
        #expect(added?.path == "/r/atlas-wt")
        let request = h.service.state.withLock { $0.worktreeAdds.first }
        #expect(request?.repo == "/r/atlas")
        #expect(request?.request == .newBranch(name: "login", base: "main"))
        guard case let .loaded(trees) = checkouts.phase else {
            Issue.record("not loaded")
            return
        }
        #expect(trees.map(\.title) == ["main", "login"])
    }

    @Test func aRefusedWorktreeIsReportedAndNothingChanges() async {
        let h = await loaded()
        let checkouts = ProjectCheckouts(projects: h.model, repoPath: "/r/atlas")
        h.service.update { $0.addWorktreeResult = .failure(DashboardError.http(status: 400, detail: "branch 'x' already exists")) }
        #expect(await checkouts.add(.newBranch(name: "x", base: nil)) == nil)
        #expect(h.model.toast?.style == .error)
        #expect(!checkouts.isAdding)
    }

    @Test func aCleanWorktreeIsRemovedWithoutForce() async {
        let h = await loaded()
        let checkouts = ProjectCheckouts(projects: h.model, repoPath: "/r/atlas")
        let tree = GitWorktree(path: "/r/atlas-wt", branch: "login")
        h.service.update { $0.statuses["/r/atlas-wt"] = GitStatus(branch: "login") }
        #expect(await checkouts.plan(removing: tree) == .clean)
        #expect(await checkouts.remove(tree, force: false) == .removed)
        #expect(h.service.state.withLock { $0.worktreeRemovals.map(\.force) } == [false])
    }

    @Test func aDirtyWorktreeNeedsConfirmationAndForce() async {
        let h = await loaded()
        let checkouts = ProjectCheckouts(projects: h.model, repoPath: "/r/atlas")
        let tree = GitWorktree(path: "/r/atlas-wt", branch: "login")
        let dirty = GitStatus(branch: "login", changed: 2, untracked: 1)
        h.service.update { $0.statuses["/r/atlas-wt"] = dirty }
        #expect(await checkouts.plan(removing: tree) == .dirty(dirty))
        // Confirmed: force goes out, and only now.
        #expect(await checkouts.remove(tree, force: true) == .removed)
        #expect(h.service.state.withLock { $0.worktreeRemovals.map(\.force) } == [true])
    }

    @Test func theRemovalMessageCountsEachDirtyFileOnce() {
        let tree = GitWorktree(path: "/r/atlas-wt", branch: "login")
        // The host's `changed` already includes the untracked and conflicted files.
        let one = ProjectDetailView.PendingRemoval(worktree: tree, plan: .dirty(GitStatus(changed: 1, untracked: 1)))
        #expect(one.message == "“atlas-wt” has 1 changed file (1 untracked). Removing it discards them.")
        let three = ProjectDetailView.PendingRemoval(worktree: tree, plan: .dirty(GitStatus(changed: 3, untracked: 1, conflicted: 1)))
        #expect(three.message == "“atlas-wt” has 3 changed files (1 untracked, 1 conflicted). Removing it discards them.")
    }

    @Test func aWorktreeTheHostCallsDirtyAfterACleanStatusAsksAgainWithoutAnError() async {
        let h = await loaded()
        let checkouts = ProjectCheckouts(projects: h.model, repoPath: "/r/atlas")
        let tree = GitWorktree(path: "/r/atlas-wt", branch: "login")
        h.service.update {
            $0.removeResults = [
                .failure(DashboardError.http(status: 400, detail: "worktree contains modified or untracked files; use --force")),
                .success(()),
            ]
        }
        #expect(await checkouts.remove(tree, force: false) == .needsForce)
        #expect(h.model.toast == nil, "the app asks the user instead of failing")
        #expect(await checkouts.remove(tree, force: true) == .removed)
        #expect(h.service.state.withLock { $0.worktreeRemovals.map(\.force) } == [false, true])
    }

    @Test func aWorktreeThatCannotBeRemovedForAnotherReasonSaysSo() async {
        let h = await loaded()
        let checkouts = ProjectCheckouts(projects: h.model, repoPath: "/r/atlas")
        h.service.update { $0.removeResults = [.failure(DashboardError.http(status: 500, detail: "git exploded"))] }
        #expect(await checkouts.remove(GitWorktree(path: "/r/x"), force: false) == .failed)
        #expect(h.model.toast?.text == "git exploded")
    }

    // MARK: Repositories

    @Test func foundReposThatAreNotAProjectYetAreOffered() async {
        let h = await loaded()
        h.service.update {
            $0.discovered = [
                DiscoveredRepo(root: "/r/atlas", label: "atlas", sessions: 9),
                DiscoveredRepo(root: "/r/docs/site", label: "site"),
                DiscoveredRepo(root: "/r/beacon", label: "beacon", sessions: 3),
            ]
        }
        let found = await h.manager.discoverRepos(scan: true, profile: nil)
        #expect(found?.map(\.label) == ["beacon"], "a repo inside a project's folder is covered by it")
        #expect(h.service.calls.contains("discoverRepos(true)"))
        let draft = h.manager.draft(for: found![0], profile: nil)
        #expect(draft.name == "beacon")
        #expect(draft.folders == [.init(path: "/r/beacon", isPrimary: true)])
    }

    @Test func aFailedDiscoveryIsReported() async {
        let h = await loaded()
        h.service.update { $0.discoverError = GatewayError.rpc(code: 5000, message: "scan failed") }
        #expect(await h.manager.discoverRepos(scan: false, profile: nil) == nil)
        #expect(h.model.toast?.text == "scan failed")
    }
}
