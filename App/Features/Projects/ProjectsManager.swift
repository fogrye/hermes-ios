import Foundation
import HermesCore
import Observation

/// What the New Project / Edit Project form edits. The look is held as the strings Desktop writes (`hsl(H 68% 58%)` swatches,
/// codicon names), `nil` for "none"; an edit sends only what differs from the stored project (`ProjectChanges.diff`).
struct ProjectDraft: Equatable {
    struct Folder: Equatable, Identifiable {
        var path: String
        var isPrimary: Bool

        var id: String { path }
    }

    var name = ""
    var description = ""
    var color: String?
    var icon: String?
    var folders: [Folder] = []
    /// The agent whose `projects.db` gets a new project (`nil`: the default agent).
    var profile: String?

    init(profile: String? = nil, folder: String? = nil, name: String = "") {
        self.profile = profile
        self.name = name
        if let folder { _ = addFolder(folder) }
    }

    init(_ ref: ProjectsModel.ProjectRef) {
        let project = ref.project
        profile = ref.profile
        name = project.name
        description = project.description ?? ""
        color = project.color
        icon = project.icon
        let primary = project.workingDirectory.map(ProjectPath.key)
        folders = project.folders.map { Folder(path: $0.path, isPrimary: ProjectPath.key($0.path) == primary) }
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSave: Bool { !trimmedName.isEmpty }
    var primaryPath: String? { folders.first(where: \.isPrimary)?.path ?? folders.first?.path }

    /// Adds a folder (the first one is the primary); `false` for an empty or repeated path.
    @discardableResult
    mutating func addFolder(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !folders.contains(where: { ProjectPath.key($0.path) == ProjectPath.key(trimmed) }) else { return false }
        folders.append(Folder(path: trimmed, isPrimary: folders.isEmpty))
        return true
    }

    /// Removes a folder; when it was the primary one the first remaining folder takes over.
    mutating func removeFolder(_ path: String) {
        let wasPrimary = folders.first { $0.path == path }?.isPrimary ?? false
        folders.removeAll { $0.path == path }
        if wasPrimary, !folders.isEmpty { folders[0].isPrimary = true }
    }

    mutating func setPrimary(_ path: String) {
        for index in folders.indices { folders[index].isPrimary = folders[index].path == path }
    }
}

/// Creating, editing, archiving and deleting stored projects. Every write goes to the agent whose `projects.db` holds the
/// project, answers into `ProjectsModel` (so the grouped list, Run In and the Projects screen agree at once) and reports a
/// refused call as a toast.
@MainActor
@Observable
final class ProjectsManager {
    /// A row of the Projects screen.
    struct Entry: Identifiable, Equatable {
        var ref: ProjectsModel.ProjectRef
        var isDefault: Bool
        var isGit: Bool
        var chatCount: Int

        var id: String { ref.project.id }
    }

    @ObservationIgnored private let projects: ProjectsModel

    init(projects: ProjectsModel) {
        self.projects = projects
    }

    private var service: any ProjectsServicing { projects.service }

    // MARK: Reading

    /// The stored projects of every agent that has been read, in the order the servers list them; `archived` picks the set.
    func entries(archived: Bool) -> [Entry] {
        projects.lists.sorted { $0.key < $1.key }.flatMap { key, list in
            list.projects.filter { $0.archived == archived }.map { project in
                Entry(
                    ref: ProjectsModel.ProjectRef(project: project, profile: key.isEmpty ? nil : key),
                    isDefault: list.activeID == project.id,
                    isGit: projects.isGit(project),
                    chatCount: projects.chatCount(of: project)
                )
            }
        }
    }

    func ref(forProjectID id: String) -> ProjectsModel.ProjectRef? { projects.ref(forProjectID: id) }

    /// Reads each agent's list (the ones not read yet) and refreshes the tree.
    func load(profiles: [String?]) async {
        for profile in profiles { await projects.ensureList(forProfile: profile) }
        await projects.refresh()
    }

    // MARK: Writing

    private func report(_ error: any Error) {
        projects.toast = .error(ProjectErrorText.describe(error))
    }

    @discardableResult
    func create(_ draft: ProjectDraft) async -> ProjectInfo? {
        guard draft.canSave else { return nil }
        let request = NewProject(
            name: draft.trimmedName,
            folders: draft.folders.map(\.path),
            primaryPath: draft.primaryPath,
            description: draft.trimmedDescription.isEmpty ? nil : draft.trimmedDescription,
            color: draft.color,
            icon: draft.icon
        )
        do {
            let project = try await service.createProject(request, profile: draft.profile)
            var list = projects.lists[ProjectsModel.key(draft.profile)] ?? ProjectList()
            list.projects.removeAll { $0.id == project.id }
            list.projects.append(project)
            projects.adopt(list, forProfile: draft.profile)
            return project
        } catch {
            report(error)
            return nil
        }
    }

    /// Saves the edited form: the name, description, colour and glyph that changed, then the folders (added, the primary one
    /// moved, removed, in that order so the project never has to guess a primary). Nothing is sent for what did not change.
    @discardableResult
    func save(_ ref: ProjectsModel.ProjectRef, draft: ProjectDraft) async -> ProjectInfo? {
        var current = ref.project
        let profile = ref.profile
        do {
            let changes = ProjectChanges.diff(
                from: current, name: draft.name, description: draft.description, color: draft.color, icon: draft.icon
            )
            if !changes.isEmpty {
                current = try await service.updateProject(id: current.id, changes: changes, profile: profile)
            }
            let have = Set(current.folders.map { ProjectPath.key($0.path) })
            for folder in draft.folders where !have.contains(ProjectPath.key(folder.path)) {
                current = try await service.addProjectFolder(id: current.id, path: folder.path, makePrimary: false, profile: profile)
            }
            if let primary = draft.primaryPath, ProjectPath.key(primary) != current.workingDirectory.map(ProjectPath.key) {
                current = try await service.setPrimaryFolder(id: current.id, path: primary, profile: profile)
            }
            let keep = Set(draft.folders.map { ProjectPath.key($0.path) })
            for folder in current.folders where !keep.contains(ProjectPath.key(folder.path)) {
                current = try await service.removeProjectFolder(id: current.id, path: folder.path, profile: profile)
            }
            if current != ref.project {
                projects.replaceList(forProfile: profile, with: current)
                projects.requestRefresh()
            }
            return current
        } catch {
            if current != ref.project { projects.replaceList(forProfile: profile, with: current) }
            report(error)
            return nil
        }
    }

    @discardableResult
    func setArchived(_ ref: ProjectsModel.ProjectRef, archived: Bool) async -> Bool {
        do {
            let list = try await service.archiveProject(id: ref.project.id, restore: !archived, profile: ref.profile)
            projects.adopt(list, forProfile: ref.profile)
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Removes the project from the registry; its folders and chats are untouched.
    @discardableResult
    func delete(_ ref: ProjectsModel.ProjectRef) async -> Bool {
        do {
            let list = try await service.deleteProject(id: ref.project.id, profile: ref.profile)
            projects.adopt(list, forProfile: ref.profile)
            return true
        } catch {
            report(error)
            return false
        }
    }

    func setDefault(_ ref: ProjectsModel.ProjectRef, isDefault: Bool) async {
        await projects.setActive(isDefault ? ref.project.id : nil, profile: ref.profile)
    }

    // MARK: Repositories

    /// Git repos the host knows (`scan` walks its scan roots) that no stored project of `profile` holds a folder of.
    func discoverRepos(scan: Bool, profile: String?) async -> [DiscoveredRepo]? {
        do {
            let found = try await service.discoverRepos(scan: scan, profile: profile)
            let folders = (projects.lists[ProjectsModel.key(profile)]?.projects ?? []).flatMap(\.folders).map(\.path)
            return found.filter { repo in !folders.contains { ProjectPath.contains(folder: $0, path: repo.root) } }
        } catch {
            report(error)
            return nil
        }
    }

    /// A new project for a repo that was found: named after it, its root the only folder.
    func draft(for repo: DiscoveredRepo, profile: String?) -> ProjectDraft {
        ProjectDraft(profile: profile, folder: repo.root, name: repo.label)
    }
}

// MARK: - One project's checkouts

/// The checkouts (worktrees) of one git project: read, added for a branch and removed, with the dirty check that decides
/// whether a removal needs force.
@MainActor
@Observable
final class ProjectCheckouts {
    enum Phase: Equatable {
        case loading
        case loaded([GitWorktree])
        case failed
    }

    /// What removing a checkout would lose.
    enum RemovalPlan: Equatable {
        case clean
        case dirty(GitStatus)
        /// The host refused a plain removal because the checkout holds changes the status did not show.
        case refused
    }

    enum Removal: Equatable {
        case removed
        /// The host refused: the checkout holds changes. Ask again with force after the user confirmed.
        case needsForce
        case failed
    }

    private(set) var phase = Phase.loading
    private(set) var branches: [GitBranch] = []
    private(set) var isAdding = false

    @ObservationIgnored private let projects: ProjectsModel
    @ObservationIgnored let repoPath: String

    init(projects: ProjectsModel, repoPath: String) {
        self.projects = projects
        self.repoPath = repoPath
    }

    private var service: any ProjectsServicing { projects.service }

    func load() async {
        do {
            phase = .loaded(try await service.gitWorktrees(path: repoPath))
        } catch {
            if case .loaded = phase { return }
            phase = .failed
        }
    }

    func loadBranches() async {
        branches = (try? await service.gitBranches(path: repoPath)) ?? branches
    }

    /// Adds a checkout; the list and the project tree follow. `nil` when the host refused (a toast says why).
    func add(_ request: NewWorktreeRequest) async -> AddedWorktree? {
        isAdding = true
        defer { isAdding = false }
        do {
            let added = try await service.addWorktree(repoPath: repoPath, request: request)
            await load()
            projects.requestRefresh()
            return added
        } catch {
            projects.toast = .error(ProjectErrorText.describe(error))
            return nil
        }
    }

    /// Whether `worktree` holds work a removal would lose. An unreadable status is treated as clean: the host's own refusal
    /// (`removal(…) == .needsForce`) still guards the removal.
    func plan(removing worktree: GitWorktree) async -> RemovalPlan {
        guard let status = try? await service.gitStatus(path: worktree.path), status.isDirty else { return .clean }
        return .dirty(status)
    }

    func remove(_ worktree: GitWorktree, force: Bool) async -> Removal {
        do {
            try await service.removeWorktree(repoPath: repoPath, worktreePath: worktree.path, force: force)
            await load()
            projects.requestRefresh()
            return .removed
        } catch {
            if !force, ProjectFailure(error) == .dirtyCheckout { return .needsForce }
            projects.toast = .error(ProjectErrorText.describe(error))
            return .failed
        }
    }
}
