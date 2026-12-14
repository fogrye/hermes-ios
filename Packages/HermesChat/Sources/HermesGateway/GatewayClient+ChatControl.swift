import Foundation
import HermesCore

// MARK: - ChatControlServicing

extension GatewayClient {
    /// `session.compress` rebuilds the transcript with an LLM summary: it legitimately takes minutes on a long chat.
    static let compressTimeout: Duration = .seconds(300)

    /// `session.steer`. A server with session authority names the turn it steers (`execution_generation`, learned from the
    /// events and receipts of the session) and refuses a steer of a turn that is no longer the current one as
    /// `stale_generation`: no turn takes it, which is the `.rejected` answer (the message goes out as an ordinary one).
    public func steer(runtimeID: String, text: String) async throws -> CorrectionStatus {
        var params: [String: JSONValue] = ["session_id": .string(runtimeID), "text": .string(text)]
        if let generation = mutationState.fences[runtimeID]?.generation { params["execution_generation"] = .number(Double(generation)) }
        do {
            let result = try await call("session.steer", .object(params), keepingErrorData: true)
            return result["status"]?.stringValue.flatMap(CorrectionStatus.init(rawValue:)) ?? .rejected
        } catch let refusal as RPCRefusal {
            if refusal.reason == "stale_generation" { return .rejected }
            throw GatewayError.rpc(code: refusal.code, message: refusal.message)
        }
    }

    /// A rewind that sends: drops the user turn `truncation.rowID` and everything after it, then sends `text`. The sidecar does
    /// both in one `prompt.submit` with truncation keys. The authority refuses those keys (`invalid_params`): its cut is the
    /// `rewind` mutation of that user row, then a plain submit (`apps/desktop/src/api/canonical-protocol.ts`
    /// `splitRewindSubmit`). The two steps are not atomic: a send that fails after the cut is a `RewindSendFailure`.
    public func submit(
        runtimeID: String, text: String, truncating truncation: Truncation, submissionID: String
    ) async throws -> SubmitReceipt {
        if hasAuthority(runtimeID) {
            try await rewind(runtimeID: runtimeID, toRow: truncation.rowID)
            do {
                let plain: [String: JSONValue] = ["session_id": .string(runtimeID), "text": .string(text)]
                return Self.receipt(from: try await submitPrompt([plain], submissionID: submissionID))
            } catch {
                throw RewindSendFailure(underlying: error)
            }
        }
        // Like Desktop's row-id rewind: `confirm_empty_truncate` is always sent (the gateway only looks at it when the cut
        // would leave nothing, i.e. when the first user turn is regenerated or edited, and ignores it otherwise).
        var params: [String: JSONValue] = [
            "session_id": .string(runtimeID), "text": .string(text),
            "truncate_before_row_id": .number(Double(truncation.rowID)), "confirm_truncate": .bool(true),
            "confirm_empty_truncate": .bool(true),
        ]
        var shapes = [params]
        if truncation.confirmedDeep {
            params["confirm_deep_truncate"] = .bool(true)
            // A server from before the deep-cut confirmation rejects the field at admission: the user already agreed.
            shapes = [params, shapes[0]]
        }
        return Self.receipt(from: try await submitPrompt(shapes, submissionID: submissionID))
    }

    /// The error code the sidecar answers a rewind whose user row is gone from the history (the app words it).
    static let messageGoneCode = 4018

    /// `session.mutate` operation `rewind`: takes the transcript back from the user row `rowID` on. A row that is not (or no
    /// longer) a user turn of the history, or that a compression summarized, is refused `invalid_params` with a detail: it is
    /// answered like the sidecar's "row gone" (`4018`). Returns the receipt (`rewound_count`, `target_message`).
    @discardableResult
    func rewind(runtimeID: String, toRow rowID: Int) async throws -> JSONValue {
        do {
            return try await mutate(
                runtimeID: runtimeID, operation: "rewind", payload: ["target_message_id": .number(Double(rowID))],
                key: [runtimeID, "rewind", String(rowID)].joined(separator: "\u{1F}")
            )
        } catch let refusal as SessionMutationRefusal where refusal.reason == "invalid_params" && refusal.detail != nil {
            throw GatewayError.rpc(code: Self.messageGoneCode, message: refusal.detail ?? "")
        }
    }

    /// The history rows of a session with their durable ids (`session.history`: `{role, text, row_id}`).
    private func historyRows(runtimeID: String) async throws -> [JSONValue] {
        try await call("session.history", .object(["session_id": .string(runtimeID)]))["messages"]?.arrayValue ?? []
    }

    static func receipt(from result: JSONValue) -> SubmitReceipt {
        let status = result["status"]?.stringValue.flatMap(SubmitReceipt.Status.init(rawValue:)) ?? .streaming
        let survivors = (result["survivor_user_row_ids"]?.arrayValue ?? []).map(\.intValue)
        return SubmitReceipt(status: status, userRowID: result["user_row_id"]?.intValue, survivorUserRowIDs: survivors)
    }

    /// The sidecar's `session.undo` is gone from the authority: an undo is the rewind of the newest user row of the history.
    public func undo(runtimeID: String) async throws -> Int {
        if hasAuthority(runtimeID) {
            let rows = try await historyRows(runtimeID: runtimeID)
            guard let row = rows.last(where: { $0["role"]?.stringValue == "user" && $0["row_id"]?.intValue != nil })?["row_id"]?.intValue
            else { return 0 }
            let receipt = try await rewind(runtimeID: runtimeID, toRow: row)
            return receipt["rewound_count"]?.intValue ?? 1
        }
        let result = try await call("session.undo", .object(["session_id": .string(runtimeID), "intent": .string("undo")]))
        return result["removed"]?.intValue ?? 0
    }

    /// `session.compress`; the authority takes it as the `compress` mutation (its receipt carries the same `summary`).
    public func compress(runtimeID: String, focus: String?) async throws -> CompressionResult {
        let focus = focus.flatMap { $0.isEmpty ? nil : $0 }
        if hasAuthority(runtimeID) {
            let payload: [String: JSONValue] = focus.map { ["focus": .string($0)] } ?? [:]
            let result = try await mutate(
                runtimeID: runtimeID, operation: "compress", payload: payload,
                key: [runtimeID, "compress", focus ?? ""].joined(separator: "\u{1F}"), timeout: Self.compressTimeout
            )
            return CompressionResult(json: result)
        }
        var params: [String: JSONValue] = ["session_id": .string(runtimeID)]
        if let focus { params["focus_topic"] = .string(focus) }
        let result = try await call("session.compress", .object(params), timeout: Self.compressTimeout)
        return CompressionResult(json: result)
    }

    /// `session.branch` (`messageCount` = the first N rows) / `session.branch_whole`; the authority has one `branch`
    /// mutation, a prefix named by the durable id of its last row (`through_message_id`).
    public func branch(runtimeID: String, messageCount: Int?) async throws -> BranchedSession {
        if hasAuthority(runtimeID) {
            var payload: [String: JSONValue] = [:]
            if let messageCount {
                let rows = try await historyRows(runtimeID: runtimeID)
                guard messageCount >= 1, messageCount <= rows.count, let row = rows[messageCount - 1]["row_id"]?.intValue else {
                    throw GatewayError.decoding("session.mutate branch: the chosen message has no durable id")
                }
                payload["through_message_id"] = .number(Double(row))
            }
            let result = try await mutate(
                runtimeID: runtimeID, operation: "branch", payload: payload,
                key: [runtimeID, "branch", String(messageCount ?? -1)].joined(separator: "\u{1F}")
            )
            guard let child = result["branched_session_id"]?.stringValue else {
                throw GatewayError.decoding("session.mutate branch: missing branched_session_id")
            }
            mutationState.profiles[child] = mutationState.profiles[runtimeID]
            return BranchedSession(
                runtimeID: child, storedID: child, title: "", parentID: runtimeID, messageCount: result["copied_messages"]?.intValue ?? 0
            )
        }
        var params: [String: JSONValue] = ["session_id": .string(runtimeID)]
        let method: String
        if let messageCount {
            params["count"] = .number(Double(messageCount))
            method = "session.branch"
        } else {
            method = "session.branch_whole"
        }
        let result = try await call(method, .object(params))
        guard let runtime = result["session_id"]?.stringValue, let stored = result["stored_session_id"]?.stringValue else {
            throw GatewayError.decoding("\(method): missing session ids")
        }
        return BranchedSession(
            runtimeID: runtime, storedID: stored, title: result["title"]?.stringValue ?? "",
            parentID: result["parent"]?.stringValue, messageCount: result["message_count"]?.intValue ?? 0
        )
    }

    public func usage(runtimeID: String) async throws -> SessionUsage {
        SessionUsage(json: try await call("session.usage", .object(["session_id": .string(runtimeID)])))
    }

    public func contextBreakdown(runtimeID: String) async throws -> ContextBreakdown {
        ContextBreakdown(json: try await call("session.context_breakdown", .object(["session_id": .string(runtimeID)])))
    }

    // MARK: Slash commands and `@` references

    private static func scope(runtimeID: String?, profile: String?, cwd: String? = nil) -> [String: JSONValue] {
        if let runtimeID { return ["session_id": .string(runtimeID)] }
        var params: [String: JSONValue] = [:]
        if let profile { params["profile"] = .string(profile) }
        // A chat's own folder is deliberate (`cwd_explicit`): the server would otherwise let the profile's `terminal.cwd` win.
        if let cwd, !cwd.isEmpty {
            params["cwd"] = .string(cwd)
            params["cwd_explicit"] = .bool(true)
        }
        return params
    }

    public func commandCatalog(runtimeID: String?, profile: String?) async throws -> CommandCatalog {
        CommandCatalog(json: try await call("commands.catalog", .object(Self.scope(runtimeID: runtimeID, profile: profile))))
    }

    public func completeSlash(text: String, runtimeID: String?, profile: String?, cwd: String?) async throws -> SlashCompletions {
        var params = Self.scope(runtimeID: runtimeID, profile: profile, cwd: cwd)
        params["text"] = .string(text)
        return SlashCompletions(json: try await call("complete.slash", .object(params)))
    }

    public func completePath(word: String, runtimeID: String?, profile: String?, cwd: String?) async throws -> [PathSuggestion] {
        var params = Self.scope(runtimeID: runtimeID, profile: profile, cwd: cwd)
        params["word"] = .string(word)
        let result = try await call("complete.path", .object(params))
        return (result["items"]?.arrayValue ?? []).compactMap(PathSuggestion.init(json:))
    }

    public func runSlash(runtimeID: String, name: String, argument: String) async throws -> SlashOutcome {
        let command = argument.isEmpty ? name : "\(name) \(argument)"
        do {
            let params: JSONValue = .object(["session_id": .string(runtimeID), "command": .string(command)])
            let result = try await call("slash.exec", params, timeout: Self.compressTimeout)
            if let outcome = SlashOutcome(json: result) { return outcome }
            throw GatewayError.decoding("slash.exec: unrecognised answer")
        } catch let error as GatewayError {
            // Skills, bundles and quick commands are not the slash worker's: `command.dispatch` knows them. Its "not a
            // quick/plugin/bundle/skill command" is routing noise, so the worker's own failure wins then.
            guard case .rpc = error else { throw error }
            do {
                let result = try await call("command.dispatch", .object([
                    "session_id": .string(runtimeID), "name": .string(name), "arg": .string(argument),
                ]))
                if let outcome = SlashOutcome(json: result) { return outcome }
            } catch let dispatchError as GatewayError {
                if case let .rpc(code, _) = dispatchError, code == 4018 { throw error }
                throw dispatchError
            }
            throw error
        }
    }

    public func attachHostImage(runtimeID: String, path: String) async throws {
        // The authority has no `image.attach` for a picture that already lies on the host: it goes along with the next submit.
        if hasAuthority(runtimeID) {
            stage(path: path, mime: Self.imageMime(ofPath: path), runtimeID: runtimeID)
            return
        }
        _ = try await call("image.attach", .object(["session_id": .string(runtimeID), "path": .string(path)]))
    }
}
