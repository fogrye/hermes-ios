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
        if let cwd = overrides.cwd {
            params["cwd"] = .string(cwd)
            params["cwd_explicit"] = .bool(true)
        }
        let result = try await createSession(params: params, overrides: overrides)
        guard let runtimeID = result["session_id"]?.stringValue else {
            throw GatewayError.decoding("session.create: missing session_id")
        }
        mutationState.attach(sessionID: runtimeID, profile: profile, snapshot: result)
        registerPrompts(in: result, runtimeID: runtimeID)
        return Self.liveSession(from: result, runtimeID: runtimeID, fallbackStoredID: runtimeID)
    }

    /// `session.create` with the chat's reasoning level and speed. The legacy gateway takes them as `reasoning_effort` and
    /// `fast`; the canonical authority refuses those keys (`invalid_params`) and takes `reasoning` and `service_tier`
    /// (`priority` is fast, `normal` is not). Whichever the server refuses, the other is sent, and remembered.
    private func createSession(params: [String: JSONValue], overrides: SessionOverrides) async throws -> JSONValue {
        guard overrides.reasoning != nil || overrides.fast != nil else { return try await call("session.create", .object(params)) }
        func carrying(canonical: Bool) -> JSONValue {
            var params = params
            if let reasoning = overrides.reasoning { params[canonical ? "reasoning" : "reasoning_effort"] = .string(reasoning.rawValue) }
            if let fast = overrides.fast {
                if canonical { params["service_tier"] = .string(fast ? "priority" : "normal") } else { params["fast"] = .bool(fast) }
            }
            return .object(params)
        }
        let canonical = mutationState.createsWithCanonicalKeys
        do {
            return try await call("session.create", carrying(canonical: canonical))
        } catch GatewayError.rpc(code: 4001, message: "invalid_params") where !canonical {
            mutationState.createsWithCanonicalKeys = true
            return try await call("session.create", carrying(canonical: true))
        }
    }

    /// The `session.create` / `session.resume` result; `info` carries the session's model, provider, reasoning and speed.
    static func liveSession(from result: JSONValue, runtimeID: String, fallbackStoredID: String) -> LiveSession {
        let info = result["info"]
        let running = result["running"]?.boolValue ?? false
        return LiveSession(
            runtimeID: runtimeID,
            storedID: result["stored_session_id"]?.stringValue ?? fallbackStoredID,
            running: running,
            model: info?["model"]?.stringValue,
            provider: info?["provider"]?.stringValue,
            reasoningEffort: info?["reasoning_effort"]?.stringValue,
            fast: info?["fast"]?.boolValue,
            openRequests: openRequests(in: result),
            cwd: info?["cwd"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            branch: info?["branch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            projectName: info?["project"]?["name"]?.stringValue,
            turnStartedAt: running ? turnStart(result["turn_started_at"] ?? info?["turn_started_at"]) : nil
        )
    }

    /// `turn_started_at`: epoch seconds of the running turn's start (`null` while idle; a failed turn the gateway keeps for a
    /// reconnecting client leaves its start behind, which is why callers read it only while `running`). Zero or a negative
    /// number is no time.
    static func turnStart(_ value: JSONValue?) -> Date? {
        guard let seconds = value?.doubleValue, seconds > 0, seconds.isFinite else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    public func resumeSession(storedID: String, profile: String?) async throws -> LiveSession {
        var params: [String: JSONValue] = ["session_id": .string(storedID)]
        if let profile { params["profile"] = .string(profile) }
        let result = try await call("session.resume", .object(params))
        guard let runtimeID = result["session_id"]?.stringValue else {
            throw GatewayError.decoding("session.resume: missing session_id")
        }
        mutationState.attach(sessionID: runtimeID, profile: profile, snapshot: result)
        registerPrompts(in: result, runtimeID: runtimeID)
        return Self.liveSession(from: result, runtimeID: runtimeID, fallbackStoredID: storedID)
    }

    /// The prompts the authority lists in a snapshot (`prompts`) can be answered like the ones its events raise.
    private func registerPrompts(in snapshot: JSONValue, runtimeID: String) {
        for prompt in Self.prompts(in: snapshot, runtimeID: runtimeID) { mutationState.prompts[prompt.id] = prompt }
    }

    static func prompts(in snapshot: JSONValue, runtimeID: String) -> [CanonicalPrompt] {
        let generation = snapshot["execution_generation"]?.intValue
        return (snapshot["prompts"]?.arrayValue ?? []).compactMap {
            CanonicalPrompt(prompt: $0, sessionID: runtimeID, generation: generation)
        }
    }

    /// `open_requests`: `[{id: "srq-…", method, params}]` — requests the server still waits on —, the `prompts` of a server
    /// with session authority (its approvals and questions), and the operation of `pending_connection` (the card a client
    /// that missed `connection.request` restores).
    static func openRequests(in result: JSONValue) -> [ServerRequest] {
        var requests = (result["open_requests"]?.arrayValue ?? []).compactMap { entry -> ServerRequest? in
            guard let id = entry["id"]?.stringValue, let method = entry["method"]?.stringValue else { return nil }
            return ServerRequestDecoder.decode(id: id, method: method, params: entry["params"] ?? .object([:]))
        }
        if let session = result["session_id"]?.stringValue {
            requests += prompts(in: result, runtimeID: session).compactMap(\.request)
        }
        if let pending = result["pending_connection"],
           let operation = ConnectionRequest(payload: pending, sessionID: result["session_id"]?.stringValue), !operation.isSettled {
            requests.append(.connection(operation))
        }
        return requests
    }

    public func submit(runtimeID: String, text: String, origin: PromptOrigin, submissionID: String) async throws -> SubmitReceipt {
        let typed: [String: JSONValue] = ["session_id": .string(runtimeID), "text": .string(text)]
        var params = typed
        switch origin {
        case .typed:
            break
        case let .voice(interrupted):
            params["voice_turn"] = .bool(true)
            if interrupted { params["interrupted"] = .bool(true) }
        case let .voiceLive(context):
            params["surface"] = .string("voice-live")
            params["voice_context"] = .string(String(context.prefix(6000)))
        }
        // A server from before voice turns rejects the voice keys at admission: it then gets a typed turn.
        let result = try await submitPrompt(origin == .typed ? [params] : [params, typed], submissionID: submissionID)
        let status = result["status"]?.stringValue.flatMap(SubmitReceipt.Status.init(rawValue:)) ?? .streaming
        return SubmitReceipt(status: status, userRowID: result["user_row_id"]?.intValue)
    }

    /// `prompt.submit` of one message. A server with session authority admits input by `submission_id` (and refuses a
    /// submit without one); answering the same id again returns the first admission's receipt, so a resend is never a second
    /// turn. An older server refuses the unknown key (`4000`): the same message is sent without it, and the connection
    /// remembers. `shapes` run from the richest to the plainest, each tried with the id first, then (once the server is known
    /// to refuse it, or has just refused it) without; a `4000` moves on to the next. The pictures staged for the session go
    /// along as `attachments` where the server takes them so (the authority); the sidecar already holds them.
    func submitPrompt(_ plain: [[String: JSONValue]], submissionID: String) async throws -> JSONValue {
        let session = plain.first?["session_id"]?.stringValue
        let staged = session.flatMap { hasAuthority($0) ? mutationState.stagedImages[$0] : nil } ?? []
        let shapes = staged.isEmpty ? plain : plain.map { shape in
            var shape = shape
            shape["attachments"] = .array(staged.map { .object(["path": .string($0.path), "mime": .string($0.mime)]) })
            return shape
        }
        var attempts: [(params: [String: JSONValue], identified: Bool)] = []
        if !mutationState.refusesSubmissionID {
            attempts += shapes.map { shape in
                var identified = shape
                identified["submission_id"] = .string(submissionID)
                return (identified, true)
            }
        }
        attempts += shapes.map { ($0, false) }
        var index = 0
        while true {
            let attempt = attempts[index]
            do {
                let result = try await call("prompt.submit", .object(attempt.params))
                if let session = attempt.params["session_id"]?.stringValue, let generation = result["execution_generation"]?.intValue {
                    mutationState.adopt(sessionID: session, revision: nil, generation: generation)
                }
                if !attempt.identified, index >= shapes.count { mutationState.refusesSubmissionID = true }
                if let session, !staged.isEmpty { mutationState.stagedImages[session]?.removeAll { sent in staged.contains(sent) } }
                return result
            } catch GatewayError.rpc(code: 4000, message: _) where index + 1 < attempts.count {
                index += 1
            }
        }
    }

    /// `session.interrupt`. A server with session authority names the generation it stops; one that has moved on (the turn
    /// already ended) answers `stale_generation`, and there is nothing left to stop.
    public func interrupt(runtimeID: String) async throws {
        var params: [String: JSONValue] = ["session_id": .string(runtimeID)]
        if let generation = mutationState.fences[runtimeID]?.generation { params["execution_generation"] = .number(Double(generation)) }
        do {
            _ = try await call("session.interrupt", .object(params), keepingErrorData: true)
        } catch let refusal as RPCRefusal {
            if refusal.reason == "stale_generation" { return }
            throw GatewayError.rpc(code: refusal.code, message: refusal.message)
        }
    }

    public func activeSessions() async throws -> [ActiveSession] {
        let result = try await call("session.active_list", .object([:]))
        return Self.activeSessions(in: result)
    }

    /// `session.active_list` rows: `{id (runtime), session_key (stored), status}`; rows without both ids are skipped.
    static func activeSessions(in result: JSONValue) -> [ActiveSession] {
        (result["sessions"]?.arrayValue ?? []).compactMap { row in
            guard let runtimeID = row["id"]?.stringValue, let storedID = row["session_key"]?.stringValue,
                  !runtimeID.isEmpty, !storedID.isEmpty else { return nil }
            return ActiveSession(runtimeID: runtimeID, storedID: storedID, status: row["status"]?.stringValue ?? "")
        }
    }

    // MARK: - GatewayServicing: per-chat model settings

    // The model pick lives in `GatewayClient+Mutation.swift`.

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

    /// `image.attach_bytes` stages the picture on the host and answers its path. The sidecar then queues it in the session; the
    /// authority does not: the picture goes out as an `attachments` entry of the session's next `prompt.submit`
    /// (`stagedImages`).
    public func attachImage(runtimeID: String, data: Data, filename: String) async throws -> AttachedImage {
        let result = try await upload("image.attach_bytes", [
            "session_id": .string(runtimeID),
            "content_base64": .string(data.base64EncodedString()),
            "filename": .string(filename),
        ])
        guard let path = result["path"]?.stringValue else { throw GatewayError.decoding("image.attach_bytes: missing path") }
        if hasAuthority(runtimeID) {
            stage(path: path, mime: result["mime"]?.stringValue ?? Self.imageMime(ofPath: path), runtimeID: runtimeID)
        }
        return AttachedImage(path: path, name: result["name"]?.stringValue ?? filename)
    }

    /// The authority takes the file as an entry of the next submit's `attachments`; a server without it queues it in the
    /// session (`image.attach`).
    public func attachUploadedImage(runtimeID: String, path: String, mime: String) async throws {
        if hasAuthority(runtimeID) {
            stage(path: path, mime: mime, runtimeID: runtimeID)
            return
        }
        _ = try await call("image.attach", .object(["session_id": .string(runtimeID), "path": .string(path)]))
    }

    public func detachImage(runtimeID: String, path: String) async throws {
        if hasAuthority(runtimeID) {
            mutationState.stagedImages[runtimeID]?.removeAll { $0.path == path }
            return
        }
        _ = try await call("image.detach", .object(["session_id": .string(runtimeID), "path": .string(path)]))
    }

    func stage(path: String, mime: String, runtimeID: String) {
        var staged = mutationState.stagedImages[runtimeID] ?? []
        if !staged.contains(where: { $0.path == path }) { staged.append(.init(path: path, mime: mime)) }
        mutationState.stagedImages[runtimeID] = staged
    }

    /// The media type of a picture by its file extension (`image.attach_bytes` names it itself).
    static func imageMime(ofPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "bmp": "image/bmp"
        default: "image/png"
        }
    }

    public func attachFile(runtimeID: String, data: Data, mimeType: String, filename: String) async throws -> AttachedFile {
        let result = try await upload("file.attach", [
            "session_id": .string(runtimeID),
            "data_url": .string("data:\(mimeType);base64,\(data.base64EncodedString())"),
            "name": .string(filename),
        ])
        guard let path = result["path"]?.stringValue else { throw GatewayError.decoding("file.attach: missing path") }
        let refPath = result["ref_path"]?.stringValue ?? path
        return AttachedFile(
            path: path,
            name: result["name"]?.stringValue ?? filename,
            refText: result["ref_text"]?.stringValue ?? "@file:\(refPath)"
        )
    }

    /// A call that carries a file. A refusal names what the server gave as its reason (`error.data`), which is what the
    /// user is shown: "permission_denied (subscription: resume required)".
    func upload(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        do {
            return try await call(method, .object(params), keepingErrorData: true)
        } catch let refusal as RPCRefusal {
            let detail = [refusal.data?["field"]?.stringValue, refusal.data?["detail"]?.stringValue]
                .compactMap { $0 }
                .joined(separator: ": ")
            throw GatewayError.rpc(code: refusal.code, message: detail.isEmpty ? refusal.message : "\(refusal.message) (\(detail))")
        }
    }

    // MARK: - GatewayServicing: answers

    public func answer(_ request: ApprovalRequest, choice: ApprovalChoice) async throws {
        if let prompt = mutationState.prompts[request.id] {
            try await respond(to: prompt, answer: .string(choice.rawValue))
            return
        }
        try reply(id: request.id, result: .object(["choice": .string(choice.rawValue)]))
    }

    /// `answers == nil` skips the question: the sidecar takes an empty result, the authority an empty answer.
    public func answer(_ request: ClarifyRequest, answers: [String: String]?) async throws {
        if let prompt = mutationState.prompts[request.id] {
            let first = request.questions.first.flatMap { answers?[$0.id] } ?? answers?.values.first ?? ""
            try await respond(to: prompt, answer: .string(first))
            return
        }
        guard let answers else {
            try reply(id: request.id, result: .object([:]))
            return
        }
        try reply(id: request.id, result: .object(["answers": .object(answers.mapValues { .string($0) })]))
    }

    /// `approval.respond` / `clarify.respond`: the session, the generation the prompt was raised in, the prompt, the answer.
    /// A prompt whose turn has moved on (answered elsewhere, or the turn ended) is refused `stale_generation`: nothing waits for
    /// the answer, which the person is told. The prompt is forgotten once the server took an answer (`resolved`, or
    /// `already_resolved` when another screen was first).
    private func respond(to prompt: CanonicalPrompt, answer: JSONValue) async throws {
        let params: JSONValue = .object([
            "session_id": .string(prompt.sessionID), "execution_generation": .number(Double(prompt.generation)),
            "prompt_id": .string(prompt.id), prompt.kind.answerField: answer,
        ])
        do {
            _ = try await call(prompt.kind.respondMethod, params, keepingErrorData: true)
            mutationState.prompts[prompt.id] = nil
        } catch let refusal as RPCRefusal {
            if refusal.code == 4001, let reason = refusal.reason {
                if reason == "stale_generation" || reason == "not_found" { mutationState.prompts[prompt.id] = nil }
                throw SessionMutationRefusal(reason: reason, operation: "prompt")
            }
            throw GatewayError.rpc(code: refusal.code, message: refusal.message)
        }
    }

    public func answer(_ request: ConnectionRequest, with answer: ConnectionAnswer) async throws {
        guard let session = request.sessionID else { throw GatewayError.decoding("connection.respond: no session") }
        let targets: [JSONValue] = answer.targets.map { target in
            var entry: [String: JSONValue] = ["name": .string(target.name), "status": .string(target.isApproved ? "approved" : "skipped")]
            if let env = target.env, !env.isEmpty { entry["env"] = .object(env.mapValues { .string($0) }) }
            return .object(entry)
        }
        var result: [String: JSONValue] = ["targets": .array(targets)]
        if answer.endsOperation { result["settled_by"] = .string("continue") }
        _ = try await call("connection.respond", .object([
            "op_id": .string(request.opID),
            "owner": .object(["type": .string("session"), "session_id": .string(session)]),
            "result": .object(result),
        ]))
    }

    public func answer(_ request: InputRequest, value: String) async throws {
        try reply(id: request.id, result: .object(["value": .string(value)]))
    }

    public func answer(_ request: OtherRequest, value: String?) async throws {
        if let value {
            try reply(id: request.id, result: .object(["value": .string(value)]))
            return
        }
        switch request.kind {
        case .themePick: try reply(id: request.id, result: .object(["cancelled": .bool(true)]))
        case .setupBeat: try reply(id: request.id, result: .object([:]))
        // "No window of mine shows this": the server settles at once once every client said so (`declines_not_shown`).
        case .unknown: try replyError(id: request.id, code: Self.notShownCode, message: "not shown")
        }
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

    // MARK: - GatewayServicing: agents (profiles)

    public func describeProfile(name: String) async throws -> ProfileDescription {
        let result = try await call("profiles.describe", .object(["name": .string(name)]))
        guard let data = try? JSONEncoder().encode(result), let description = try? JSONDecoder().decode(ProfileDescription.self, from: data)
        else { throw GatewayError.decoding("profiles.describe: unexpected result") }
        return description
    }

    public func configureProfile(name: String, changes: ProfileChanges) async throws -> ProfileConfigureResult {
        var params: [String: JSONValue] = ["name": .string(name)]
        if let soul = changes.soul { params["soul"] = .string(soul) }
        if let description = changes.description { params["description"] = .string(description) }
        if let model = changes.model {
            params["model"] = .string(model.model)
            params["provider"] = .string(model.provider)
            if changes.confirmExpensiveModel { params["confirm_expensive_model"] = .bool(true) }
        }
        if let skills = changes.disabledSkills { params["disabled_skills"] = .array(skills.map { .string($0) }) }
        if let toolsets = changes.enabledToolsets { params["enabled_toolsets"] = .array(toolsets.map { .string($0) }) }
        if let servers = changes.enabledMCPServers { params["enabled_mcp_servers"] = .array(servers.map { .string($0) }) }
        if let uiMeta = changes.uiMeta { params["ui_meta"] = .object(uiMeta.mapValues { $0 }) }
        if let revisions = changes.uiMetaExpectedRevisions {
            params["ui_meta_expected_revisions"] = .object(revisions.mapValues { .number(Double($0)) })
        }
        return ProfileConfigureResult(result: try await call("profiles.configure", .object(params)))
    }

    public func createProfile(_ profile: NewProfile) async throws -> ProfileCreation {
        var params: [String: JSONValue] = [
            "name": .string(profile.name),
            "description": .string(profile.description),
            "no_skills": .bool(profile.noSkills),
            "mirror_credentials": .bool(profile.mirrorCredentials),
        ]
        if let cloneFrom = profile.cloneFrom { params["clone_from"] = .string(cloneFrom) }
        if let soul = profile.soul { params["soul"] = .string(soul) }
        if let model = profile.model {
            params["model"] = .string(model.model)
            params["provider"] = .string(model.provider)
        }
        let result = try await call("profiles.create", .object(params))
        return ProfileCreation(
            name: result["name"]?.stringValue ?? profile.name,
            soulWritten: result["soul_written"]?.boolValue ?? false,
            modelSet: result["model_set"]?.boolValue ?? false
        )
    }

    public func setProfileAvatar(name: String, imageData: Data, mimeType: String) async throws {
        _ = try await call("profiles.set_asset", .object([
            "name": .string(name), "asset": .string("avatar"),
            "data": .string("data:\(mimeType);base64,\(imageData.base64EncodedString())"),
        ]))
    }

    public func clearProfileAvatar(name: String) async throws {
        _ = try await call("profiles.set_asset", .object(["name": .string(name), "asset": .string("avatar"), "clear": .bool(true)]))
    }

    public func profileReasoning(name: String) async throws -> ReasoningEffort {
        let result = try await call("config.get", .object(["key": .string("reasoning"), "profile": .string(name)]))
        return ReasoningEffort(serverValue: result["value"]?.stringValue) ?? .default
    }

    public func setProfileReasoning(name: String, effort: ReasoningEffort) async throws {
        _ = try await call("config.set", .object([
            "key": .string("reasoning"), "value": .string(effort.rawValue), "scope": .string("global"), "profile": .string(name),
        ]))
    }
}
