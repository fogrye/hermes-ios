import Foundation
import HermesCore

/// The project tree and the git routes of the Projects feature (`ProjectsRESTServicing`). The tree is the all-agents
/// read the web dashboard's sidebar uses; the git routes answer for the host's own checkouts.
extension DashboardClient: ProjectsRESTServicing {
    /// Every chat of a project is listed by id; 2000 is the dashboard's own cap.
    private static let treeSessionLimit = 2000

    public func projectTree(previewLimit: Int) async throws -> ProjectTree {
        try await getJSON("/api/profiles/projects/tree", query: [
            URLQueryItem(name: "preview_limit", value: String(previewLimit)),
            URLQueryItem(name: "session_limit", value: String(Self.treeSessionLimit)),
        ])
    }

    public func gitWorktrees(path: String) async throws -> [GitWorktree] {
        struct Envelope: Decodable { var worktrees: [GitWorktree] }
        let envelope: Envelope = try await getJSON("/api/git/worktrees", query: [URLQueryItem(name: "path", value: path)])
        return envelope.worktrees
    }

    public func gitBranches(path: String) async throws -> [GitBranch] {
        struct Envelope: Decodable { var branches: [GitBranch] }
        let envelope: Envelope = try await getJSON("/api/git/branches", query: [URLQueryItem(name: "path", value: path)])
        return envelope.branches
    }

    public func gitStatus(path: String) async throws -> GitStatus {
        try await getJSON("/api/git/status", query: [URLQueryItem(name: "path", value: path)])
    }

    public func addWorktree(repoPath: String, request: NewWorktreeRequest) async throws -> AddedWorktree {
        var body: [String: JSONValue] = ["path": .string(repoPath)]
        switch request {
        case let .newBranch(name, base):
            body["name"] = .string(name)
            body["branch"] = .string(name)
            if let base { body["base"] = .string(base) }
        case let .existingBranch(branch):
            body["existingBranch"] = .string(branch)
        }
        return try await decoded(Call(method: .post, path: "/api/git/worktree/add", body: Self.json(body)))
    }

    public func removeWorktree(repoPath: String, worktreePath: String, force: Bool) async throws {
        let body = try Self.json(["path": .string(repoPath), "worktreePath": .string(worktreePath), "force": .bool(force)])
        let (data, response) = try await send(Call(method: .post, path: "/api/git/worktree/remove", body: body))
        try Self.ensureSuccess(data, response)
    }
}
