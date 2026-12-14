import Foundation
import HermesCore

/// An error answer whose `error.data` the caller reads (`call(…, keepingErrorData: true)`).
struct RPCRefusal: Error, Equatable {
    var code: Int
    var message: String
    var data: JSONValue?

    /// The canonical authority's wire code of a typed refusal (`error.data.reason`).
    var reason: String? { data?["reason"]?.stringValue }
}

/// What this client knows about the connected server's session authority: the fences each session's next
/// `session.mutate` must present, the request a lost answer may be retried with, the guarded-model tokens, and which
/// dialect the server speaks. The server owns the truth; everything here is replaced by what it answers.
struct SessionMutationState {
    struct Fences: Equatable {
        var revision: Int
        var generation: Int
    }

    /// One pick on the wire. Presenting the same request id with the same fences and payload again is the contract's
    /// exact retry (the server answers the stored receipt); anything else is a new request.
    struct Retained {
        var key: String
        var requestID: String
        var fences: Fences
        var payload: [String: JSONValue]
    }

    var fences: [String: Fences] = [:]
    var retained: Retained?
    /// The profile each attached session of the session authority belongs to (as `session.create` / `session.resume` were
    /// asked for it). The authority addresses a session by profile and session id: any session-scoped request of a chat of
    /// another agent (a Bot Chat) that names no profile is answered `not_found` (`permission_denied` for a send), as if the
    /// chat were gone. `scoped(_:)` adds it to every such request.
    var profiles: [String: String] = [:]
    /// `confirm` tokens of guarded model picks (`confirmation_required`), by pick.
    var confirmTokens: [String: String] = [:]
    /// The server answered `session.mutate` with "unknown method": it predates the revision-fenced authority.
    var mutationUnsupported = false
    /// `session.create` refused the legacy `reasoning_effort` / `fast` keys: the server takes `reasoning` / `service_tier`.
    var createsWithCanonicalKeys = false
    /// `prompt.submit` refused `submission_id` as an unknown key (`4000`): the server predates the session authority, which
    /// admits input by it. Sends skip the key until the next connection.
    var refusesSubmissionID = false
    /// The server answered `session.workspace.move` with "unknown method": a chat is re-homed by the `workspace` mutation.
    var movesByMutation = false
    /// Pictures staged on the host for a session's next `prompt.submit` (`image.attach_bytes`, a rewound message's own).
    /// The sidecar queues them in the session itself; the authority takes them as `attachments` of the submit.
    var stagedImages: [String: [StagedImage]] = [:]
    /// The approvals and questions the server raised as `approval.request` / `clarify.request` events (and listed in a
    /// snapshot's `prompts`), by prompt id. The authority takes their answers as `approval.respond` / `clarify.respond`,
    /// fenced by the generation the prompt was raised in; the sidecar's server requests (`srq-…`) are replied to instead.
    var prompts: [String: CanonicalPrompt] = [:]

    struct StagedImage: Equatable {
        var path: String
        var mime: String
    }

    /// A new connection may reach another server (or the same one upgraded): learn again.
    mutating func serverChanged() {
        mutationUnsupported = false
        createsWithCanonicalKeys = false
        refusesSubmissionID = false
        movesByMutation = false
        prompts = [:]
    }

    /// The `session.create` / `session.resume` snapshot names the session's fences. Servers that predate the authority
    /// name none, and need no profile on session requests either. `profile` is the one the session was created or resumed under.
    mutating func attach(sessionID: String, profile: String?, snapshot: JSONValue) {
        guard let revision = snapshot["revision"]?.intValue, let generation = snapshot["execution_generation"]?.intValue else { return }
        fences[sessionID] = Fences(revision: revision, generation: generation)
        profiles[sessionID] = profile.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `params` of a request about an attached session, addressed to that session's profile.
    func scoped(_ params: JSONValue) -> JSONValue {
        guard case var .object(fields) = params, fields["profile"] == nil,
              let session = fields["session_id"]?.stringValue, let profile = profiles[session] else { return params }
        fields["profile"] = .string(profile)
        return .object(fields)
    }

    /// A receipt or a refusal names the fences a session has reached; they only move forward.
    mutating func adopt(sessionID: String, revision: Int?, generation: Int?) {
        var current = fences[sessionID] ?? Fences(revision: 0, generation: 0)
        if let revision { current.revision = max(current.revision, revision) }
        if let generation { current.generation = max(current.generation, generation) }
        fences[sessionID] = current
    }
}

extension GatewayClient {
    // MARK: - Model pick

    /// A model pick is the revision-fenced, retry-idempotent `session.mutate` operation `model`; the authority refuses
    /// `config.set model` (`use_session_mutation_model`). A server that does not know `session.mutate` still takes the
    /// legacy `config.set`.
    public func setSessionModel(
        runtimeID: String, provider: String, model: String, confirmExpensive: Bool
    ) async throws -> ModelSwitchResult {
        if !mutationState.mutationUnsupported {
            do {
                return try await mutateModel(
                    runtimeID: runtimeID, provider: provider, model: model, confirmExpensive: confirmExpensive
                )
            } catch GatewayError.rpc(code: Self.methodNotFound, message: _) {
                mutationState.mutationUnsupported = true
            }
        }
        return try await setSessionModelOverConfig(
            runtimeID: runtimeID, provider: provider, model: model, confirmExpensive: confirmExpensive
        )
    }

    static let methodNotFound = -32601

    /// `session.mutate` operation `model`; payload `{model, provider?, confirm?}` (`persistence/authority/runtime.py`
    /// `ModelPick`).
    private func mutateModel(runtimeID: String, provider: String, model: String, confirmExpensive: Bool) async throws -> ModelSwitchResult {
        let key = [runtimeID, provider, model].joined(separator: "\u{1F}")
        var payload: [String: JSONValue] = ["model": .string(model)]
        if !provider.isEmpty { payload["provider"] = .string(provider) }
        if confirmExpensive, let token = mutationState.confirmTokens[key] { payload["confirm"] = .string(token) }

        let confirms = payload["confirm"] != nil
        let result = try await mutate(runtimeID: runtimeID, operation: "model", payload: payload, key: key) {
            if confirms { self.mutationState.confirmTokens[key] = nil }
        }
        switch result["status"]?.stringValue {
        case "confirmation_required":
            // Nothing was written. The token is bound to this target and revision; the user's confirmed resend carries it.
            if let token = result["confirm"]?.stringValue { mutationState.confirmTokens[key] = token }
            return .confirmationRequired(message: result["confirm_message"]?.stringValue ?? "")
        case "deferred":
            // The session runs a turn: the pick is stored and lands when the next turn starts.
            return .applied(model: result["model"]?.stringValue ?? model, deferred: true)
        default:
            mutationState.confirmTokens[key] = nil
            return .applied(model: result["model"]?.stringValue ?? model, deferred: false)
        }
    }

    /// Whether `runtimeID` lives under the server's session authority: its `session.create` / `session.resume` snapshot named
    /// the fences, and the server did not answer `session.mutate` with "unknown method". Such a session is changed by
    /// `session.mutate` operations (rewind, compress, branch, workspace) and takes what it sends in `prompt.submit` params;
    /// the sidecar's own methods of those names are gone from it.
    func hasAuthority(_ runtimeID: String) -> Bool {
        !mutationState.mutationUnsupported && mutationState.fences[runtimeID] != nil
    }

    /// One revision-fenced, retry-idempotent `session.mutate` of the operation `operation`; returns its receipt.
    ///
    /// The fences come from the session's snapshot (`session.create`, `session.resume`) and from every receipt and refusal
    /// since; a session this client has no snapshot of presents zeros. A turn or another viewer's write moves them without
    /// telling this client, and the server then refuses `revision_conflict` / `stale_generation` naming the current ones: the
    /// operation is re-applied at those fences once, as a new request (a refusal wrote nothing). An answer lost in transit
    /// (timeout, closed socket) keeps its request id: the next identical call (same `key` and payload) is the exact retry.
    /// A typed refusal throws `SessionMutationRefusal`; `onRefusal` runs first. Any other failure (an unknown method
    /// included) throws `GatewayError`.
    func mutate(
        runtimeID: String,
        operation: String,
        payload: [String: JSONValue],
        key: String,
        timeout: Duration? = nil,
        onRefusal: () -> Void = {}
    ) async throws -> JSONValue {
        var refencesLeft = 1
        while true {
            let attempt = pendingMutation(key: key, runtimeID: runtimeID, payload: payload)
            let params: JSONValue = .object([
                "session_id": .string(runtimeID),
                "request_id": .string(attempt.requestID),
                "expected_revision": .number(Double(attempt.fences.revision)),
                "expected_generation": .number(Double(attempt.fences.generation)),
                "operation": .string(operation),
                "payload": .object(payload),
            ])
            let result: JSONValue
            do {
                result = try await call("session.mutate", params, timeout: timeout, keepingErrorData: true)
            } catch let refusal as RPCRefusal {
                // The owner answered: nothing was written, and its answer is final for this request.
                mutationState.retained = nil
                guard refusal.code == 4001, let reason = refusal.reason else {
                    throw GatewayError.rpc(code: refusal.code, message: refusal.message)
                }
                if reason == "revision_conflict" || reason == "stale_generation" {
                    mutationState.adopt(
                        sessionID: runtimeID, revision: refusal.data?["revision"]?.intValue,
                        generation: refusal.data?["execution_generation"]?.intValue
                    )
                    if refencesLeft > 0, refusal.data?["revision"]?.intValue != nil {
                        refencesLeft -= 1
                        continue
                    }
                }
                onRefusal()
                throw SessionMutationRefusal(reason: reason, operation: operation, detail: refusal.data?["detail"]?.stringValue)
            }
            mutationState.retained = nil
            mutationState.adopt(
                sessionID: runtimeID, revision: result["revision"]?.intValue, generation: result["execution_generation"]?.intValue
            )
            return result
        }
    }

    /// The request to send for `key`: the retained one while the same mutation is still unanswered, else a new one at the
    /// session's current fences.
    private func pendingMutation(key: String, runtimeID: String, payload: [String: JSONValue]) -> SessionMutationState.Retained {
        if let retained = mutationState.retained, retained.key == key, retained.payload == payload { return retained }
        let fences = mutationState.fences[runtimeID] ?? .init(revision: 0, generation: 0)
        let retained = SessionMutationState.Retained(key: key, requestID: UUID().uuidString.lowercased(), fences: fences, payload: payload)
        mutationState.retained = retained
        return retained
    }

    /// The legacy sidecar's pick: `config.set key=model value="<model> --provider <slug>"`.
    private func setSessionModelOverConfig(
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
}
