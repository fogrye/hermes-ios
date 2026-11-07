import Foundation
import HermesCore
import Synchronization

/// Scriptable `ProjectsServicing`. Every call is recorded in `calls`; the project store behaves like the server's (create,
/// update, folders, archive, delete and set-active change `lists`; reads return it).
final class FakeProjects: ProjectsServicing {
    struct State {
        var calls: [String] = []
        var tree = ProjectTree()
        var treeError: (any Error)?
        /// Held (after the call was recorded) until the gate opens.
        var treeGate: AsyncGate?
        var lists: [String: ProjectList] = [:]
        var listError: (any Error)?
        var worktrees: [String: [GitWorktree]] = [:]
        var worktreesError: (any Error)?
        var branches: [String: [GitBranch]] = [:]
        var statuses: [String: GitStatus] = [:]
        var statusError: (any Error)?
        var discovered: [DiscoveredRepo] = []
        var discoverError: (any Error)?
        /// Fails every project write (create, update, folders, archive, delete, set-active).
        var writeError: (any Error)?
        /// Scripted answers of `moveSession`, consumed in order; the last one repeats.
        var moveResults: [Result<WorkspaceMove, any Error>] = [.success(WorkspaceMove(cwd: "/moved"))]
        var moves: [(storedID: String, profile: String?, cwd: String)] = []
        var worktreeAdds: [(repo: String, request: NewWorktreeRequest)] = []
        var addWorktreeResult: Result<AddedWorktree, any Error> = .success(AddedWorktree(path: "/r/.worktrees/new", branch: "new"))
        var worktreeRemovals: [(repo: String, path: String, force: Bool)] = []
        /// Scripted answers of `removeWorktree`, consumed in order; the last one repeats.
        var removeResults: [Result<Void, any Error>] = [.success(())]
        var created: [(project: NewProject, profile: String?)] = []
        var updates: [(id: String, changes: ProjectChanges, profile: String?)] = []
        var nextID = 1
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func calls(prefix: String) -> [String] { calls.filter { $0.hasPrefix(prefix) } }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    private func record(_ call: String) {
        state.withLock { $0.calls.append(call) }
    }

    private func key(_ profile: String?) -> String { ProfileScope.normalized(profile) ?? "" }

    private func writeFailure() throws {
        if let error = state.withLock({ $0.writeError }) { throw error }
    }

    private func modify(_ id: String, _ profile: String?, _ change: (inout ProjectInfo) -> Void) throws -> ProjectInfo {
        try writeFailure()
        return try state.withLock { state in
            let key = key(profile)
            guard var list = state.lists[key], let index = list.projects.firstIndex(where: { $0.id == id }) else {
                throw GatewayError.rpc(code: 5062, message: "no such project")
            }
            change(&list.projects[index])
            state.lists[key] = list
            return list.projects[index]
        }
    }

    // MARK: REST

    func projectTree(previewLimit: Int) async throws -> ProjectTree {
        record("projectTree")
        let (tree, error, gate) = state.withLock { ($0.tree, $0.treeError, $0.treeGate) }
        await gate?.wait()
        if let error { throw error }
        return tree
    }

    func gitWorktrees(path: String) async throws -> [GitWorktree] {
        record("gitWorktrees(\(path))")
        if let error = state.withLock({ $0.worktreesError }) { throw error }
        return state.withLock { $0.worktrees[path] ?? [] }
    }

    func gitBranches(path: String) async throws -> [GitBranch] {
        record("gitBranches(\(path))")
        return state.withLock { $0.branches[path] ?? [] }
    }

    func gitStatus(path: String) async throws -> GitStatus {
        record("gitStatus(\(path))")
        if let error = state.withLock({ $0.statusError }) { throw error }
        return state.withLock { $0.statuses[path] ?? GitStatus() }
    }

    func addWorktree(repoPath: String, request: NewWorktreeRequest) async throws -> AddedWorktree {
        record("addWorktree(\(repoPath))")
        state.withLock { $0.worktreeAdds.append((repoPath, request)) }
        return try state.withLock { $0.addWorktreeResult }.get()
    }

    func removeWorktree(repoPath: String, worktreePath: String, force: Bool) async throws {
        record("removeWorktree(\(worktreePath),\(force))")
        let result = state.withLock { state in
            state.worktreeRemovals.append((repoPath, worktreePath, force))
            return state.removeResults.count > 1 ? state.removeResults.removeFirst() : state.removeResults[0]
        }
        try result.get()
    }

    // MARK: Gateway

    func projects(profile: String?) async throws -> ProjectList {
        record("projects(\(key(profile)))")
        if let error = state.withLock({ $0.listError }) { throw error }
        return state.withLock { $0.lists[key(profile)] ?? ProjectList() }
    }

    func createProject(_ project: NewProject, profile: String?) async throws -> ProjectInfo {
        record("createProject(\(project.name))")
        try writeFailure()
        return state.withLock { state in
            state.created.append((project, profile))
            let id = "p_new\(state.nextID)"
            state.nextID += 1
            let primary = project.primaryPath ?? project.folders.first
            let info = ProjectInfo(
                id: id, slug: project.name.lowercased(), name: project.name, description: project.description, icon: project.icon,
                color: project.color, primaryPath: primary,
                folders: project.folders.map { ProjectFolder(path: $0, isPrimary: $0 == primary) }
            )
            var list = state.lists[key(profile)] ?? ProjectList()
            list.projects.append(info)
            if project.activate { list.activeID = id }
            state.lists[key(profile)] = list
            return info
        }
    }

    func updateProject(id: String, changes: ProjectChanges, profile: String?) async throws -> ProjectInfo {
        record("updateProject(\(id))")
        state.withLock { $0.updates.append((id, changes, profile)) }
        return try modify(id, profile) { project in
            if let name = changes.name { project.name = name }
            if let description = changes.description { project.description = description.isEmpty ? nil : description }
            if let color = changes.color { project.color = color.isEmpty ? nil : color }
            if let icon = changes.icon { project.icon = icon.isEmpty ? nil : icon }
        }
    }

    func addProjectFolder(id: String, path: String, makePrimary: Bool, profile: String?) async throws -> ProjectInfo {
        record("addProjectFolder(\(id),\(path),\(makePrimary))")
        return try modify(id, profile) { project in
            if makePrimary {
                for index in project.folders.indices { project.folders[index].isPrimary = false }
                project.primaryPath = path
            }
            project.folders.append(ProjectFolder(path: path, isPrimary: makePrimary))
        }
    }

    func removeProjectFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo {
        record("removeProjectFolder(\(id),\(path))")
        return try modify(id, profile) { project in
            let wasPrimary = project.folders.first { $0.path == path }?.isPrimary ?? false
            project.folders.removeAll { $0.path == path }
            if wasPrimary, !project.folders.isEmpty {
                project.folders[0].isPrimary = true
                project.primaryPath = project.folders[0].path
            }
            if project.folders.isEmpty { project.primaryPath = nil }
        }
    }

    func setPrimaryFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo {
        record("setPrimaryFolder(\(id),\(path))")
        return try modify(id, profile) { project in
            for index in project.folders.indices { project.folders[index].isPrimary = project.folders[index].path == path }
            project.primaryPath = path
        }
    }

    func archiveProject(id: String, restore: Bool, profile: String?) async throws -> ProjectList {
        record("archiveProject(\(id),\(restore))")
        _ = try modify(id, profile) { $0.archived = !restore }
        return state.withLock { $0.lists[key(profile)] ?? ProjectList() }
    }

    func deleteProject(id: String, profile: String?) async throws -> ProjectList {
        record("deleteProject(\(id))")
        try writeFailure()
        return try state.withLock { state in
            let key = key(profile)
            guard var list = state.lists[key], list.projects.contains(where: { $0.id == id }) else {
                throw GatewayError.rpc(code: 5062, message: "no such project")
            }
            list.projects.removeAll { $0.id == id }
            if list.activeID == id { list.activeID = nil }
            state.lists[key] = list
            return list
        }
    }

    func setActiveProject(id: String?, profile: String?) async throws -> String? {
        record("setActiveProject(\(id ?? "nil"),\(key(profile)))")
        try writeFailure()
        return state.withLock { state in
            var list = state.lists[key(profile)] ?? ProjectList()
            list.activeID = id
            state.lists[key(profile)] = list
            return id
        }
    }

    func discoverRepos(scan: Bool, profile: String?) async throws -> [DiscoveredRepo] {
        record("discoverRepos(\(scan))")
        if let error = state.withLock({ $0.discoverError }) { throw error }
        return state.withLock { $0.discovered }
    }

    func moveSession(storedID: String, profile: String?, to cwd: String) async throws -> WorkspaceMove {
        record("moveSession(\(storedID),\(cwd))")
        let result = state.withLock { state in
            state.moves.append((storedID, profile, cwd))
            return state.moveResults.count > 1 ? state.moveResults.removeFirst() : state.moveResults[0]
        }
        return try result.get()
    }
}
