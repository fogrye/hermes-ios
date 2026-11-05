import Foundation
import HermesCore

// MARK: - GatewayServicing: sessions

extension GatewayClient {
    public func createSession(
        profile: String?, title: String?, hidden: Bool, overrides: SessionOverrides
    ) async throws -> LiveSession {
        var params: [String: JSONValue] = ["source": .string("gui")]
        if let profile { params["profile"] = .string(profile) }
        if let title { params["title"] = .string(title) }
        if hidden {
            params["hidden"] = .bool(true)
            params["follow_profile_config"] = .bool(true)
        }
        if let model = overrides.model {
            params["model"] = .string(model.model)
            params["provider"] = .string(model.provider)
        }
        if let reasoning = overrides.reasoning { params["reasoning_effort"] = .string(reasoning.rawValue) }
        if let fast = overrides.fast { params["fast"] = .bool(fast) }
        let result = try await call("session.create", .object(params))
        guard let runtimeID = result["session_id"]?.stringValue else {
            throw GatewayError.decoding("session.create: missing session_id")
        }
        return Self.liveSession(from: result, runtimeID: runtimeID, fallbackStoredID: runtimeID)
    }

    /// The `session.create` / `session.resume` result; `info` carries the session's model, provider, reasoning and speed.
    static func liveSession(from result: JSONValue, runtimeID: String, fallbackStoredID: String) -> LiveSession {
        let info = result["info"]
        return LiveSession(
            runtimeID: runtimeID,
            storedID: result["stored_session_id"]?.stringValue ?? fallbackStoredID,
            running: result["running"]?.boolValue ?? false,
            model: info?["model"]?.stringValue,
            provider: info?["provider"]?.stringValue,
            reasoningEffort: info?["reasoning_effort"]?.stringValue,
            fast: info?["fast"]?.boolValue,
            openRequests: openRequests(in: result)
        )
    }

    public func resumeSession(storedID: String, profile: String?) async throws -> LiveSession {
        var params: [String: JSONValue] = ["session_id": .string(storedID)]
        if let profile { params["profile"] = .string(profile) }
        let result = try await call("session.resume", .object(params))
        guard let runtimeID = result["session_id"]?.stringValue else {
            throw GatewayError.decoding("session.resume: missing session_id")
        }
        return Self.liveSession(from: result, runtimeID: runtimeID, fallbackStoredID: storedID)
    }

    /// `open_requests`: `[{id: "srq-…", method, params}]` — requests the server still waits on.
    static func openRequests(in result: JSONValue) -> [ServerRequest] {
        (result["open_requests"]?.arrayValue ?? []).compactMap { entry in
            guard let id = entry["id"]?.stringValue, let method = entry["method"]?.stringValue else { return nil }
            return ServerRequestDecoder.decode(id: id, method: method, params: entry["params"] ?? .object([:]))
        }
    }

    public func submit(runtimeID: String, text: String) async throws -> SubmitReceipt {
        let result = try await call("prompt.submit", .object(["session_id": .string(runtimeID), "text": .string(text)]))
        let status = result["status"]?.stringValue.flatMap(SubmitReceipt.Status.init(rawValue:)) ?? .streaming
        return SubmitReceipt(status: status, userRowID: result["user_row_id"]?.intValue)
    }

    public func interrupt(runtimeID: String) async throws {
        _ = try await call("session.interrupt", .object(["session_id": .string(runtimeID)]))
    }

    // MARK: - GatewayServicing: per-chat model settings

    public func setSessionModel(
        runtimeID: String, provider: String, model: String, confirmExpensive: Bool
    ) async throws -> ModelSwitchResult {
        var params: [String: JSONValue] = [
            "session_id": .string(runtimeID),
            "key": .string("model"),
            "value": .string("\(model) --provider \(provider)"),
        ]
        if confirmExpensive { params["confirm_expensive_model"] = .bool(true) }
        let result = try await call("config.set", .object(params))
        if result["confirm_required"]?.boolValue == true {
            return .confirmationRequired(message: result["confirm_message"]?.stringValue ?? result["warning"]?.stringValue ?? "")
        }
        return .applied(model: result["value"]?.stringValue ?? model, deferred: result["deferred"]?.boolValue ?? false)
    }

    public func setSessionReasoning(runtimeID: String, effort: ReasoningEffort) async throws {
        _ = try await call("config.set", .object([
            "session_id": .string(runtimeID), "key": .string("reasoning"), "value": .string(effort.rawValue),
        ]))
    }

    public func setSessionFast(runtimeID: String, enabled: Bool) async throws {
        _ = try await call("config.set", .object([
            "session_id": .string(runtimeID), "key": .string("fast"), "value": .string(enabled ? "fast" : "normal"),
        ]))
    }

    public func attachImage(runtimeID: String, data: Data, filename: String) async throws -> AttachedImage {
        let result = try await call("image.attach_bytes", .object([
            "session_id": .string(runtimeID),
            "content_base64": .string(data.base64EncodedString()),
            "filename": .string(filename),
        ]))
        guard let path = result["path"]?.stringValue else { throw GatewayError.decoding("image.attach_bytes: missing path") }
        return AttachedImage(path: path, name: result["name"]?.stringValue ?? filename)
    }

    public func detachImage(runtimeID: String, path: String) async throws {
        _ = try await call("image.detach", .object(["session_id": .string(runtimeID), "path": .string(path)]))
    }

    public func attachFile(runtimeID: String, data: Data, mimeType: String, filename: String) async throws -> AttachedFile {
        let result = try await call("file.attach", .object([
            "session_id": .string(runtimeID),
            "data_url": .string("data:\(mimeType);base64,\(data.base64EncodedString())"),
            "name": .string(filename),
        ]))
        guard let path = result["path"]?.stringValue else { throw GatewayError.decoding("file.attach: missing path") }
        let refPath = result["ref_path"]?.stringValue ?? path
        return AttachedFile(
            path: path,
            name: result["name"]?.stringValue ?? filename,
            refText: result["ref_text"]?.stringValue ?? "@file:\(refPath)"
        )
    }

    // MARK: - GatewayServicing: answers

    public func answer(_ request: ApprovalRequest, choice: ApprovalChoice) async throws {
        try reply(id: request.id, result: .object(["choice": .string(choice.rawValue)]))
    }

    public func answer(_ request: ClarifyRequest, answers: [String: String]?) async throws {
        guard let answers else {
            try reply(id: request.id, result: .object([:]))
            return
        }
        try reply(id: request.id, result: .object(["answers": .object(answers.mapValues { .string($0) })]))
    }

    // MARK: - GatewayServicing: bots

    public func listBots() async throws -> [BotProfile] {
        let result = try await call("profiles.list", .object([:]))
        guard let rows = result["profiles"]?.arrayValue else { throw GatewayError.decoding("profiles.list: missing profiles") }
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        return rows.compactMap { row in
            guard let data = try? encoder.encode(row) else { return nil }
            return try? decoder.decode(BotProfile.self, from: data)
        }
    }

    public func botAvatar(profile: String) async throws -> Data? {
        let result = try await call("profiles.get_asset", .object(["name": .string(profile), "asset": .string("avatar")]))
        guard result["found"]?.boolValue == true, let dataURL = result["data"]?.stringValue,
              let comma = dataURL.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
    }
}
