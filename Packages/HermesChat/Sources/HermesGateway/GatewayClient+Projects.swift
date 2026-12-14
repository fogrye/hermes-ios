import Foundation
import HermesCore

// MARK: - ProjectsGatewayServicing

extension GatewayClient: ProjectsGatewayServicing {
    public func projects(profile: String?) async throws -> ProjectList {
        let result = try await call("projects.list", Self.projectParams(profile: profile))
        return try Self.decode(ProjectList.self, from: result, method: "projects.list")
    }

    public func createProject(_ project: NewProject, profile: String?) async throws -> ProjectInfo {
        var params: [String: JSONValue] = [
            "name": .string(project.name),
            "folders": .array(project.folders.map(JSONValue.string)),
        ]
        if let primary = project.primaryPath { params["primary_path"] = .string(primary) }
        if let description = project.description { params["description"] = .string(description) }
        if let color = project.color { params["color"] = .string(color) }
        if let icon = project.icon { params["icon"] = .string(icon) }
        if project.activate { params["use"] = .bool(true) }
        let result = try await call("projects.create", Self.projectParams(profile: profile, params))
        return try Self.project(in: result, method: "projects.create")
    }

    public func updateProject(id: String, changes: ProjectChanges, profile: String?) async throws -> ProjectInfo {
        var params: [String: JSONValue] = ["id": .string(id)]
        if let name = changes.name { params["name"] = .string(name) }
        if let description = changes.description { params["description"] = .string(description) }
        if let color = changes.color { params["color"] = .string(color) }
        if let icon = changes.icon { params["icon"] = .string(icon) }
        let result = try await call("projects.update", Self.projectParams(profile: profile, params))
        return try Self.project(in: result, method: "projects.update")
    }

    public func addProjectFolder(id: String, path: String, makePrimary: Bool, profile: String?) async throws -> ProjectInfo {
        let params: [String: JSONValue] = ["id": .string(id), "path": .string(path), "is_primary": .bool(makePrimary)]
        let result = try await call("projects.add_folder", Self.projectParams(profile: profile, params))
        return try Self.project(in: result, method: "projects.add_folder")
    }

    public func removeProjectFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo {
        let result = try await call(
            "projects.remove_folder", Self.projectParams(profile: profile, ["id": .string(id), "path": .string(path)])
        )
        return try Self.project(in: result, method: "projects.remove_folder")
    }

    public func setPrimaryFolder(id: String, path: String, profile: String?) async throws -> ProjectInfo {
        let result = try await call(
            "projects.set_primary", Self.projectParams(profile: profile, ["id": .string(id), "path": .string(path)])
        )
        return try Self.project(in: result, method: "projects.set_primary")
    }

    public func archiveProject(id: String, restore: Bool, profile: String?) async throws -> ProjectList {
        let result = try await call(
            "projects.archive", Self.projectParams(profile: profile, ["id": .string(id), "restore": .bool(restore)])
        )
        return try Self.decode(ProjectList.self, from: result, method: "projects.archive")
    }

    public func deleteProject(id: String, profile: String?) async throws -> ProjectList {
        let result = try await call("projects.delete", Self.projectParams(profile: profile, ["id": .string(id)]))
        return try Self.decode(ProjectList.self, from: result, method: "projects.delete")
    }

    public func setActiveProject(id: String?, profile: String?) async throws -> String? {
        var params: [String: JSONValue] = [:]
        if let id { params["id"] = .string(id) }
        let result = try await call("projects.set_active", Self.projectParams(profile: profile, params))
        return result["active_id"]?.stringValue
    }

    public func discoverRepos(scan: Bool, profile: String?) async throws -> [DiscoveredRepo] {
        let result = try await call("projects.discover_repos", Self.projectParams(profile: profile, ["scan": .bool(scan)]))
        guard let rows = result["repos"]?.arrayValue else { throw GatewayError.decoding("projects.discover_repos: missing repos") }
        return try rows.map { try Self.decode(DiscoveredRepo.self, from: $0, method: "projects.discover_repos") }
    }

    /// Re-homes a stored chat. The sidecar's `session.workspace.move` (by `session_key`) is gone from a server with session
    /// authority, which takes the `workspace` mutation of the session instead (the stored id is its session id; the profile
    /// names whose chat it is). Learned from the server's "unknown method", not asked again until the next connection.
    public func moveSession(storedID: String, profile: String?, to cwd: String) async throws -> WorkspaceMove {
        let result: JSONValue
        if mutationState.movesByMutation {
            result = try await moveByMutation(storedID: storedID, profile: profile, cwd: cwd)
        } else {
            do {
                let params: [String: JSONValue] = ["session_key": .string(storedID), "cwd": .string(cwd)]
                result = try await call("session.workspace.move", Self.projectParams(profile: profile, params))
            } catch GatewayError.rpc(code: Self.methodNotFound, message: _) {
                mutationState.movesByMutation = true
                result = try await moveByMutation(storedID: storedID, profile: profile, cwd: cwd)
            }
        }
        return WorkspaceMove(
            cwd: result["cwd"]?.stringValue ?? cwd,
            branch: result["branch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            gitRepoRoot: result["git_repo_root"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private func moveByMutation(storedID: String, profile: String?, cwd: String) async throws -> JSONValue {
        if mutationState.profiles[storedID] == nil, let profile = ProfileScope.normalized(profile) {
            mutationState.profiles[storedID] = profile
        }
        return try await mutate(
            runtimeID: storedID, operation: "workspace", payload: ["cwd": .string(cwd)],
            key: [storedID, "workspace", cwd].joined(separator: "\u{1F}")
        )
    }

    // MARK: Wire helpers

    /// Every project method is profile-scoped; the default agent is the unscoped one.
    static func projectParams(profile: String?, _ params: [String: JSONValue] = [:]) -> JSONValue {
        var params = params
        if let profile = ProfileScope.normalized(profile) { params["profile"] = .string(profile) }
        return .object(params)
    }

    static func project(in result: JSONValue, method: String) throws -> ProjectInfo {
        guard let node = result["project"], !node.isNull else { throw GatewayError.decoding("\(method): missing project") }
        return try decode(ProjectInfo.self, from: node, method: method)
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue, method: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
        } catch {
            throw GatewayError.decoding("\(method): unexpected result")
        }
    }
}
