import Foundation

/// The REST half of the Projects surface: the all-agents project tree and the git routes (`/api/git/*`).
public protocol ProjectsRESTServicing: Sendable {
    /// `GET /api/profiles/projects/tree`: project → repo → lane for every agent at once, each node with its newest
    /// `previewLimit` chats and the ids of all of them. Lanes come back without their chats (not hydrated).
    func projectTree(previewLimit: Int) async throws -> ProjectTree

    /// `GET /api/git/worktrees`: the checkouts of the repo at `path`, main tree first.
    func gitWorktrees(path: String) async throws -> [GitWorktree]
    /// `GET /api/git/branches`: local branches first, then remote-tracking ones with no local head.
    func gitBranches(path: String) async throws -> [GitBranch]
    /// `GET /api/git/status`.
    func gitStatus(path: String) async throws -> GitStatus
    /// `POST /api/git/worktree/add`.
    func addWorktree(repoPath: String, request: NewWorktreeRequest) async throws -> AddedWorktree
    /// `POST /api/git/worktree/remove`. Without `force` a checkout that holds changes is refused.
    func removeWorktree(repoPath: String, worktreePath: String, force: Bool) async throws
}

/// The gateway half (`projects.*`, `session.workspace.move`). Every call is scoped to one agent's `projects.db`
/// (`nil` is the default agent).
public protocol ProjectsGatewayServicing: Sendable {
    func projects(profile: String?) async throws -> ProjectList
    func createProject(_ project: NewProject, profile: String?) async throws -> ProjectInfo
    func updateProject(id: String, changes: ProjectChanges, profile: String?) async throws -> ProjectInfo
    func addProjectFolder(id: String, path: String, makePrimary: Bool, profile: String?) async throws -> ProjectInfo
    func removeProjectFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo
    func setPrimaryFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo
    /// Answers the whole list, as the server does.
    func archiveProject(id: String, restore: Bool, profile: String?) async throws -> ProjectList
    /// Hard delete of the registry entry; files stay. Answers the whole list.
    func deleteProject(id: String, profile: String?) async throws -> ProjectList
    /// `nil` clears the active project. Answers the active id.
    func setActiveProject(id: String?, profile: String?) async throws -> String?
    /// `scan` asks the host to walk its repo-scan roots.
    func discoverRepos(scan: Bool, profile: String?) async throws -> [DiscoveredRepo]
    /// `session.workspace.move`: re-homes a stored chat (and a live agent bound to it) to `cwd`.
    func moveSession(storedID: String, profile: String?, to cwd: String) async throws -> WorkspaceMove
}

public protocol ProjectsServicing: ProjectsRESTServicing, ProjectsGatewayServicing {}

/// Reading the failures of project calls.
public enum ProjectFailure: Equatable, Sendable {
    /// The folder already belongs to another project (`5063` "folder already belongs to project …").
    case folderTaken(String)
    /// The project (or session) no longer exists (`5062` "no such project", `4007` "session not found").
    case gone
    /// The folder does not exist on the host (`4017`, or git refusing a path).
    case missingFolder(String)
    /// A turn runs in the chat, so it cannot be re-homed now.
    case busy
    /// A checkout that holds changes (git refuses to remove it without force).
    case dirtyCheckout
    /// The chat has to be attached to this socket before the server will move it.
    case needsAttach
    case other(String)

    public init(_ error: any Error) {
        switch error {
        case let GatewayError.rpc(code, message):
            let lower = message.lowercased()
            if lower.contains("already belongs to project") {
                self = .folderTaken(message)
            } else if code == 5062 || lower.contains("no such project") || lower.contains("session not found") {
                self = .gone
            } else if code == 4017 || lower.contains("does not exist") {
                self = .missingFolder(message)
            } else if lower.contains("busy") {
                self = .busy
            } else if lower.contains("attach") {
                self = .needsAttach
            } else {
                self = .other(message)
            }
        case let DashboardError.http(_, detail):
            let text = detail ?? "The request failed."
            let lower = text.lowercased()
            if lower.contains("contains modified or untracked files") || lower.contains("use --force") {
                self = .dirtyCheckout
            } else if lower.contains("does not exist") || lower.contains("no such file") {
                self = .missingFolder(text)
            } else {
                self = .other(text)
            }
        case DashboardError.notFound:
            self = .gone
        default:
            self = .other("")
        }
    }
}
