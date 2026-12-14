import Foundation
import HermesCore

/// An approval or a question of a server with session authority. The authority does not ask the client a JSON-RPC request
/// (`srq-…`) for these: it publishes an `approval.request` / `clarify.request` event keyed by `prompt_id` (and lists the open
/// ones in the `prompts` of a `session.create` / `session.resume` snapshot), and takes the answer as `approval.respond` /
/// `clarify.respond`, naming the session, the `execution_generation` the prompt was raised in and the prompt
/// (`gateway/session_pending_controls.py`, `apps/desktop/src/api/client.ts` `deliverCanonicalPrompt`).
///
/// The app shows both as the cards of the sidecar's requests: `request` is the same `ServerRequest`, its id the prompt id.
public struct CanonicalPrompt: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case approval, clarify

        var respondMethod: String { rawValue + ".respond" }
        var answerField: String { self == .approval ? "choice" : "answer" }
    }

    var id: String
    var kind: Kind
    var sessionID: String
    /// The turn the prompt belongs to; a prompt whose turn has moved on is answered `stale_generation`.
    var generation: Int
    /// The prompt in the shape of the sidecar's request params (`ServerRequestDecoder`).
    var params: JSONValue

    var request: ServerRequest? { ServerRequestDecoder.decode(id: id, method: kind.rawValue, params: params) }

    /// An `approval.request` / `clarify.request` event (`params`: `type`, `session_id`, `execution_generation`, `payload`).
    /// `nil` for any other event or one without a session or prompt id.
    init?(eventParams params: JSONValue) {
        guard let type = params["type"]?.stringValue, type == "approval.request" || type == "clarify.request",
              let payload = params["payload"] else { return nil }
        var session = params["session_id"]?.stringValue
        if session?.isEmpty ?? true { session = payload["session_id"]?.stringValue }
        self.init(prompt: payload, sessionID: session, generation: params["execution_generation"]?.intValue)
    }

    /// One prompt as the authority describes it (`{kind, prompt_id, execution_generation, …}`): an event payload or an entry
    /// of a snapshot's `prompts`.
    init?(prompt: JSONValue, sessionID: String?, generation: Int?) {
        guard let kind = prompt["kind"]?.stringValue.flatMap(Kind.init(rawValue:)),
              let id = prompt["prompt_id"]?.stringValue, !id.isEmpty,
              let sessionID, !sessionID.isEmpty else { return nil }
        self.id = id
        self.kind = kind
        self.sessionID = sessionID
        self.generation = prompt["execution_generation"]?.intValue ?? generation ?? 0
        let choices: [JSONValue] = prompt["choices"]?.arrayValue ?? []
        switch kind {
        case .approval:
            var fields: [String: JSONValue] = [
                "session_id": .string(sessionID), "request_id": .string(id), "choices": .array(choices),
                "allow_permanent": .bool(choices.contains(.string("always"))),
            ]
            for key in ["command", "description"] { if let value = prompt[key] { fields[key] = value } }
            params = .object(fields)
        case .clarify:
            // One question per prompt (the app does not declare `clarify_batch`); a batch names its questions itself.
            let questions: JSONValue = prompt["questions"].flatMap { $0.arrayValue != nil ? $0 : nil } ?? .array([
                .object([
                    "qid": .string(id), "question": prompt["question"] ?? .string(""), "choices": .array(choices),
                    "multi_select": prompt["multi_select"] ?? .bool(false),
                ]),
            ])
            params = .object(["session_id": .string(sessionID), "questions": questions])
        }
    }
}

extension GatewayEventDecoder {
    /// The event that withdraws a prompt: it was answered (here or on another screen), or its turn ended.
    static func promptSettled(type: String, payload: JSONValue) -> GatewayEvent.Kind? {
        guard type == "approval.settled" || type == "clarify.settled", let id = payload["prompt_id"]?.stringValue else { return nil }
        return .requestCancelled(requestID: id)
    }
}
