import HermesCore

/// The Projects service of the signed-in account: the REST half (`DashboardClient`: project tree, git) and the gateway half
/// (`GatewayClient`: `projects.*`, moving a chat) behind one protocol, so the view models are tested with one fake.
struct LiveProjects: ProjectsServicing {
    let rest: any ProjectsRESTServicing
    let gateway: any ProjectsGatewayServicing

    func projectTree(previewLimit: Int) async throws -> ProjectTree { try await rest.projectTree(previewLimit: previewLimit) }
    func gitWorktrees(path: String) async throws -> [GitWorktree] { try await rest.gitWorktrees(path: path) }
    func gitBranches(path: String) async throws -> [GitBranch] { try await rest.gitBranches(path: path) }
    func gitStatus(path: String) async throws -> GitStatus { try await rest.gitStatus(path: path) }
    func addWorktree(repoPath: String, request: NewWorktreeRequest) async throws -> AddedWorktree {
        try await rest.addWorktree(repoPath: repoPath, request: request)
    }

    func removeWorktree(repoPath: String, worktreePath: String, force: Bool) async throws {
        try await rest.removeWorktree(repoPath: repoPath, worktreePath: worktreePath, force: force)
    }

    func projects(profile: String?) async throws -> ProjectList { try await gateway.projects(profile: profile) }
    func createProject(_ project: NewProject, profile: String?) async throws -> ProjectInfo {
        try await gateway.createProject(project, profile: profile)
    }

    func updateProject(id: String, changes: ProjectChanges, profile: String?) async throws -> ProjectInfo {
        try await gateway.updateProject(id: id, changes: changes, profile: profile)
    }

    func addProjectFolder(id: String, path: String, makePrimary: Bool, profile: String?) async throws -> ProjectInfo {
        try await gateway.addProjectFolder(id: id, path: path, makePrimary: makePrimary, profile: profile)
    }

    func removeProjectFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo {
        try await gateway.removeProjectFolder(id: id, path: path, profile: profile)
    }

    func setPrimaryFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo {
        try await gateway.setPrimaryFolder(id: id, path: path, profile: profile)
    }

    func archiveProject(id: String, restore: Bool, profile: String?) async throws -> ProjectList {
        try await gateway.archiveProject(id: id, restore: restore, profile: profile)
    }

    func deleteProject(id: String, profile: String?) async throws -> ProjectList {
        try await gateway.deleteProject(id: id, profile: profile)
    }

    func setActiveProject(id: String?, profile: String?) async throws -> String? {
        try await gateway.setActiveProject(id: id, profile: profile)
    }

    func discoverRepos(scan: Bool, profile: String?) async throws -> [DiscoveredRepo] {
        try await gateway.discoverRepos(scan: scan, profile: profile)
    }

    func moveSession(storedID: String, profile: String?, to cwd: String) async throws -> WorkspaceMove {
        try await gateway.moveSession(storedID: storedID, profile: profile, to: cwd)
    }
}
