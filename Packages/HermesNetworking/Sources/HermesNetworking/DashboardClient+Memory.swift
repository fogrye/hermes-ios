import Foundation
import HermesCore

/// Agent memory (`MemoryServicing`): the entries of `MEMORY.md` / `USER.md` through the learning-graph routes, the memory
/// section of the config, external providers and Clear.
extension DashboardClient {

    public func memoryEntries(profile: String?) async throws -> [MemoryEntry] {
        let graph: MemoryGraph = try await getJSON("/api/learning/graph", query: [profileItem(profile)])
        return graph.entries
    }

    public func memoryEntryText(id: String, profile: String?) async throws -> String {
        struct Envelope: Decodable { var content: String? }
        let (data, response) = try await send(Call(
            method: .get, path: "/api/learning/node", query: [URLQueryItem(name: "id", value: id), profileItem(profile)]
        ))
        try Self.ensureMemorySuccess(data, response)
        return try decodeJSON(Envelope.self, from: data).content ?? ""
    }

    public func updateMemoryEntry(id: String, text: String, profile: String?) async throws {
        let body = try Self.json(["id": .string(id), "content": .string(text)])
        let (data, response) = try await send(Call(method: .put, path: "/api/learning/node", query: [profileItem(profile)], body: body))
        try Self.ensureMemorySuccess(data, response)
    }

    public func deleteMemoryEntry(id: String, profile: String?) async throws {
        let body = try Self.json(["id": .string(id)])
        let (data, response) = try await send(Call(method: .delete, path: "/api/learning/node", query: [profileItem(profile)], body: body))
        try Self.ensureMemorySuccess(data, response)
    }

    public func memorySettings(profile: String?) async throws -> MemorySettings {
        try await getJSON("/api/config", query: [profileItem(profile)])
    }

    public func setMemoryFile(_ file: MemoryFile, enabled: Bool, profile: String?) async throws {
        let body = try Self.json(MemorySettings.configBody(file: file, enabled: enabled))
        let (data, response) = try await send(Call(method: .put, path: "/api/config", query: [profileItem(profile)], body: body))
        try Self.ensureSuccess(data, response)
    }

    public func memoryStatus(profile: String?) async throws -> MemoryStatus {
        try await getJSON("/api/memory", query: [profileItem(profile)])
    }

    public func selectMemoryProvider(_ name: String, profile: String?) async throws {
        let body = try Self.json(["provider": .string(name)])
        let (data, response) = try await send(Call(method: .put, path: "/api/memory/provider", query: [profileItem(profile)], body: body))
        try Self.ensureSuccess(data, response)
    }

    public func memoryProviderConfig(name: String, profile: String?) async throws -> MemoryProviderConfig {
        try await getJSON(Self.memoryProviderPath(name), query: [profileItem(profile)])
    }

    public func saveMemoryProviderConfig(name: String, values: [String: JSONValue], profile: String?) async throws {
        let body = try Self.json(["values": .object(values)])
        let (data, response) = try await send(Call(
            method: .put, path: Self.memoryProviderPath(name), query: [profileItem(profile)], body: body
        ))
        try Self.ensureSuccess(data, response)
    }

    /// A reset acts on the files themselves, so the server wants the agent named even for the default one (a backend
    /// that serves several agents refuses an unnamed target).
    public func resetMemory(_ target: MemoryResetTarget, profile: String?) async throws -> [String] {
        struct Reply: Decodable { var deleted: [String]? }
        let body = try Self.json(["target": .string(target.rawValue)])
        let call = Call(method: .post, path: "/api/memory/reset", query: [profileItem(profile ?? "default")], body: body)
        let reply: Reply = try await decoded(call)
        return reply.deleted ?? []
    }

    private static func memoryProviderPath(_ name: String) -> String { "/api/memory/providers/\(pathComponent(name))/config" }

    /// The learning-node routes answer a refused change with 400/404 and a `detail`: an entry whose text changed (or that
    /// is gone) is "stale", an edit the store will not take (over budget, empty) is `rejected`.
    private static func ensureMemorySuccess(_ data: Data, _ response: HTTPURLResponse) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let detail = errorDetail(in: data)
        switch (response.statusCode, detail) {
        case (400, let detail?) where detail.contains("stale") || detail.contains("out of range"),
             (404, let detail?) where detail.contains("stale") || detail.contains("out of range") || detail.hasSuffix("not found"):
            throw MemoryError.entryChanged
        case (400, let detail?):
            throw MemoryError.rejected(detail)
        default:
            try ensureSuccess(data, response)
        }
    }
}
