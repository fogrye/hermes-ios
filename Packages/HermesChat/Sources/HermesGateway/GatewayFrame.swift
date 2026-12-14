import Foundation
import HermesCore

/// JSON-RPC id. Client requests use integers; server requests use `srq-…` strings; heartbeats use strings.
public enum RPCID: Hashable, Sendable {
    case int(Int)
    case string(String)

    init?(_ value: JSONValue?) {
        switch value {
        case let .number(number)?:
            guard number.rounded() == number else { return nil }
            self = .int(Int(number))
        case let .string(text)?:
            self = .string(text)
        default:
            return nil
        }
    }

    var jsonValue: JSONValue {
        switch self {
        case let .int(value): .number(Double(value))
        case let .string(value): .string(value)
        }
    }
}

public struct RPCErrorBody: Hashable, Sendable {
    public var code: Int
    public var message: String
    /// `error.data`: the canonical authority's refusals name their `reason` and the session's current fences here.
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

/// One decoded line of the `/api/ws` stream.
public enum GatewayFrame: Hashable, Sendable {
    /// Response to a client request (`result` xor `error`).
    case response(id: RPCID?, result: JSONValue?, error: RPCErrorBody?)
    case event(GatewayEvent)
    /// The server asks the client something; answer with the same `id`.
    case serverRequest(id: String, method: String, params: JSONValue)
    /// An open connection operation of a session, or its next state.
    case connection(ConnectionRequest)
    /// An approval or a question of a server with session authority (an `approval.request` / `clarify.request` event).
    case prompt(CanonicalPrompt)

    // MARK: Decoding

    /// Decodes one JSON object. Throws `GatewayError.decoding` for malformed or unrecognizable lines.
    public static func decode(line: String) throws -> Self {
        guard let root = JSONValue.parse(line), case let .object(object) = root else {
            throw GatewayError.decoding("not a JSON object")
        }
        let id = RPCID(object["id"])
        if let method = object["method"]?.stringValue {
            if method == "event" {
                guard let params = object["params"], let event = GatewayEventDecoder.decode(params: params) else {
                    throw GatewayError.decoding("malformed event")
                }
                // `connection.request` / `connection.update` are events on the wire but a card to answer: they go the way of
                // the requests (a frame without a session stays an ordinary event, which nothing consumes).
                if let operation = ConnectionRequest(eventParams: params) { return .connection(operation) }
                // Likewise `approval.request` / `clarify.request`: the authority's form of the sidecar's approval and question.
                if let prompt = CanonicalPrompt(eventParams: params) { return .prompt(prompt) }
                return .event(event)
            }
            guard let id else { throw GatewayError.decoding("request without id: \(method)") }
            let idText: String
            switch id {
            case let .string(text): idText = text
            case let .int(value): idText = String(value)
            }
            return .serverRequest(id: idText, method: method, params: object["params"] ?? .object([:]))
        }
        if let error = object["error"], case let .object(body) = error {
            let code = body["code"]?.intValue ?? 0
            let message = body["message"]?.stringValue ?? ""
            return .response(id: id, result: nil, error: RPCErrorBody(code: code, message: message, data: body["data"]))
        }
        if object["result"] != nil || id != nil {
            return .response(id: id, result: object["result"] ?? .null, error: nil)
        }
        throw GatewayError.decoding("unrecognized frame")
    }

    /// One WebSocket message may hold several newline-separated JSON objects. Undecodable lines are skipped.
    public static func frames(in message: String) -> [Self] {
        // Split on byte 0x0A only: JSON text may contain raw U+0085 / U+2028 / U+2029, which `isNewline` would split.
        message.utf8.split(separator: UInt8(ascii: "\n")).compactMap { bytes in
            guard let decoded = String(bytes: bytes, encoding: .utf8) else { return nil }
            let line = decoded.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            return try? decode(line: line)
        }
    }

    // MARK: Encoding (one JSON object + "\n")

    public static func encodeRequest(id: Int, method: String, params: JSONValue) -> String {
        encode(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": params])
    }

    public static func encodeResult(id: String, result: JSONValue) -> String {
        encode(["jsonrpc": .string("2.0"), "id": .string(id), "result": result])
    }

    public static func encodeError(id: String, code: Int, message: String) -> String {
        encode([
            "jsonrpc": .string("2.0"), "id": .string(id),
            "error": .object(["code": .number(Double(code)), "message": .string(message)]),
        ])
    }

    static func encodeHeartbeat(id: String) -> String {
        encode(["jsonrpc": .string("2.0"), "id": .string(id), "method": .string("gateway.ping"), "params": .object([:])])
    }

    private static func encode(_ object: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding a JSONValue tree cannot fail.
        let data = (try? encoder.encode(JSONValue.object(object))) ?? Data("{}".utf8)
        guard let text = String(bytes: data, encoding: .utf8) else { return "{}\n" }
        return text + "\n"
    }
}

// MARK: - Event decoding

enum GatewayEventDecoder {
    static func decode(params: JSONValue) -> GatewayEvent? {
        guard let type = params["type"]?.stringValue else { return nil }
        let payload = params["payload"] ?? .object([:])
        var session = params["session_id"]?.stringValue
        if session?.isEmpty ?? true { session = payload["session_id"]?.stringValue }
        if session?.isEmpty == true { session = nil }
        let seq = params["seq"]?.intValue
        return GatewayEvent(
            sessionID: session, seq: seq, kind: type.hasPrefix("subagent.")
                ? .subagent(DelegateAgent.update(fromEvent: type, payload: payload, sessionID: session))
                : kind(type: type, payload: payload),
            offset: type == "message.delta" ? payload["offset"]?.intValue : nil,
            usage: usage(type: type, payload: payload),
            executionGeneration: params["execution_generation"]?.intValue
        )
    }

    /// Token counters ride `session.info`, `session.usage` and `message.complete`.
    private static func usage(type: String, payload: JSONValue) -> SessionUsage? {
        guard type == "session.info" || type == "session.usage" || type == "message.complete",
              let usage = payload["usage"], usage.objectValue != nil else { return nil }
        return SessionUsage(json: usage)
    }

    private static func sideCompletion(_ kind: SideTaskKind, _ payload: JSONValue) -> SideCompletion {
        SideCompletion(
            kind: kind, taskID: payload["task_id"]?.stringValue ?? "", question: payload["question"]?.stringValue,
            text: payload["text"]?.stringValue ?? ""
        )
    }

    private static func kind(type: String, payload: JSONValue) -> GatewayEvent.Kind {
        switch type {
        case "gateway.ready":
            return .gatewayReady
        case "message.start":
            return .messageStart(turnID: payload["turn_id"]?.stringValue)
        case "message.delta":
            return .messageDelta(
                text: payload["text"]?.stringValue,
                segment: payload["segment"]?.intValue,
                turnID: payload["turn_id"]?.stringValue
            )
        case "message.interim":
            return .messageInterim(text: payload["text"]?.stringValue ?? "")
        case "message.complete":
            let status = payload["status"]?.stringValue.flatMap(MessageCompletion.Status.init(rawValue:)) ?? .complete
            var errorMessage = payload["error"]?.stringValue
            if errorMessage == nil { errorMessage = payload["error"]?["message"]?.stringValue }
            let reasoning = payload["reasoning"]?.stringValue
            return .messageComplete(MessageCompletion(
                text: payload["text"]?.stringValue ?? "",
                status: status,
                reasoning: reasoning?.isEmpty == true ? nil : reasoning,
                errorMessage: errorMessage,
                finalAssistantRowID: payload["persisted_turn"]?["final_assistant_row_id"]?.intValue
            ))
        case "reasoning.delta":
            return .reasoningDelta(text: payload["text"]?.stringValue ?? "")
        case "reasoning.available":
            return .reasoningAvailable(text: payload["text"]?.stringValue ?? "")
        case "thinking.delta":
            return .thinkingStatus(text: payload["text"]?.stringValue ?? "")
        case "status.update":
            return .statusUpdate(kind: payload["kind"]?.stringValue, text: payload["text"]?.stringValue)
        case "session.title":
            return .sessionTitle(
                storedSessionID: payload["session_id"]?.stringValue ?? payload["stored_session_id"]?.stringValue,
                title: payload["title"]?.stringValue ?? ""
            )
        case "session.info":
            let running = payload["running"]?.boolValue
            return .sessionInfo(
                model: payload["model"]?.stringValue,
                provider: payload["provider"]?.stringValue,
                running: running,
                reasoningEffort: payload["reasoning_effort"]?.stringValue,
                fast: payload["fast"]?.boolValue,
                turnStartedAt: running == true ? GatewayClient.turnStart(payload["turn_started_at"]) : nil
            )
        case "sessions.changed":
            return .sessionsChanged
        case "cron.changed":
            return .cronChanged
        case "error":
            return .error(message: payload["message"]?.stringValue ?? "Unknown error")
        case "btw.complete":
            return .sideComplete(sideCompletion(.aside, payload))
        case "background.complete":
            return .sideComplete(sideCompletion(.background, payload))
        case "session.control.update":
            return .sessionControl(SessionControl(json: payload))
        case "request.cancel":
            return .requestCancelled(requestID: payload["id"]?.stringValue ?? "")
        case "approval.cancelled":
            let ids = payload["request_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return .approvalCancelled(requestIDs: ids)
        default:
            return promptSettled(type: type, payload: payload) ?? toolKind(type: type, payload: payload) ?? .unknown(type: type)
        }
    }

    private static func toolKind(type: String, payload: JSONValue) -> GatewayEvent.Kind? {
        switch type {
        case "tool.generating":
            return .toolGenerating(name: payload["name"]?.stringValue ?? "")
        case "tool.start":
            return .toolStart(ToolStart(
                toolID: payload["tool_id"]?.stringValue ?? "",
                name: payload["name"]?.stringValue ?? "",
                context: payload["context"]?.stringValue,
                args: payload["args"]
            ))
        case "tool.progress":
            var percent = payload["percent"]?.doubleValue
            if percent == nil, let progress = payload["progress"]?.doubleValue, let total = payload["total"]?.doubleValue, total > 0 {
                percent = progress / total * 100
            }
            var message = payload["message"]?.stringValue
            if message == nil { message = payload["progress"]?.stringValue }
            return .toolProgress(toolID: payload["tool_id"]?.stringValue ?? "", message: message, percent: percent)
        case "tool.complete":
            return .toolComplete(ToolCompletion(
                toolID: payload["tool_id"]?.stringValue ?? "",
                name: payload["name"]?.stringValue ?? "",
                args: payload["args"],
                duration: payload["duration_s"]?.doubleValue,
                result: payload["result"],
                summary: payload["summary"]?.stringValue,
                inlineDiff: payload["inline_diff"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            ))
        default:
            return nil
        }
    }
}

// MARK: - Server request decoding

enum ServerRequestDecoder {
    /// `nil` for methods the app does not answer (the caller replies -32601) or malformed approval/clarify params.
    static func decode(id: String, method: String, params: JSONValue) -> ServerRequest? {
        let session = params["session_id"]?.stringValue
        switch method {
        case "approval":
            var choices = params["choices"]?.arrayValue?
                .compactMap { $0.stringValue.flatMap(ApprovalChoice.init(rawValue:)) } ?? []
            if choices.isEmpty {
                choices = [.once]
                if params["allow_session"]?.boolValue != false { choices.append(.session) }
                if params["allow_permanent"]?.boolValue != false { choices.append(.always) }
                choices.append(.deny)
            }
            return .approval(ApprovalRequest(
                id: id,
                sessionID: session,
                command: params["command"]?.stringValue ?? "",
                description: params["description"]?.stringValue ?? "",
                choices: choices,
                toolName: params["tool_name"]?.stringValue,
                approvalRequestID: params["request_id"]?.stringValue
            ))
        case "clarify":
            guard let questions = params["questions"]?.arrayValue else { return nil }
            let parsed = questions.compactMap { question -> ClarifyQuestion? in
                guard let qid = question["qid"]?.stringValue else { return nil }
                return ClarifyQuestion(
                    id: qid,
                    question: question["question"]?.stringValue ?? "",
                    choices: question["choices"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                    multiSelect: question["multi_select"]?.boolValue ?? false
                )
            }
            return .clarify(ClarifyRequest(id: id, sessionID: session, questions: parsed))
        default:
            return decodePrompt(id: id, method: method, params: params)
        }
    }
}
