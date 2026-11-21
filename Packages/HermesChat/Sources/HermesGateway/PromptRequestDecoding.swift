import Foundation
import HermesCore

// Decoding of the prompts beyond approval and clarify (see `PromptRequests.swift`), tolerant of fields a newer gateway adds.

extension ConnectionRequest {
    /// The `connection.request` / `connection.update` event of a session (`params`: `type`, `session_id`, `payload`), or the
    /// `pending_connection` snapshot of `session.resume` (pass its payload and the session). `nil` for another event, a
    /// frame without a session (an account-level operation is Desktop's) or one without an operation id.
    init?(eventParams params: JSONValue) {
        guard let type = params["type"]?.stringValue, type == "connection.request" || type == "connection.update",
              let payload = params["payload"] else { return nil }
        var session = params["session_id"]?.stringValue
        if session?.isEmpty ?? true { session = payload["session_id"]?.stringValue }
        guard let session, !session.isEmpty else { return nil }
        self.init(payload: payload, sessionID: session)
    }

    init?(payload: JSONValue, sessionID: String?) {
        guard let opID = payload["op_id"]?.stringValue, !opID.isEmpty else { return nil }
        let targets = (payload["targets"]?.arrayValue ?? []).compactMap(ConnectionTarget.init(json:))
        let isDirectory = payload["display"]?.objectValue != nil
        self.init(
            opID: opID, sessionID: sessionID, seq: payload["seq"]?.intValue ?? 0,
            deadlineAt: payload["deadline_at"]?.doubleValue ?? 0,
            toolCallID: payload["tool_call_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            targets: targets, isSettled: payload["settled"]?.boolValue ?? false, isDirectory: isDirectory && targets.isEmpty
        )
    }
}

extension ConnectionTarget {
    init?(json: JSONValue) {
        guard let name = json["name"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        let launch = json["launch"].flatMap { value -> ConnectionLaunch? in
            guard let target = value["target"]?.stringValue else { return nil }
            return ConnectionLaunch(
                isRemote: value["kind"]?.stringValue == "remote", target: target,
                env: value["env"]?.arrayValue?.compactMap(\.stringValue) ?? [], cwd: value["cwd"]?.stringValue
            )
        }
        let fields = (json["required_env"]?.arrayValue ?? []).compactMap { field -> ConnectionEnvField? in
            guard let name = field["name"]?.stringValue, !name.isEmpty else { return nil }
            return ConnectionEnvField(
                name: name, prompt: field["prompt"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                isRequired: field["required"]?.boolValue ?? false, isSecret: field["secret"]?.boolValue ?? false,
                defaultValue: field["default"]?.stringValue ?? ""
            )
        }
        let kind = json["kind"]?.stringValue ?? "mcp"
        self.init(
            name: name,
            kind: ["mcp", "connector", "plugin", "skill"].contains(kind) ? kind : "mcp",
            action: json["action"]?.stringValue ?? "install",
            state: json["state"]?.stringValue.flatMap(ConnectionTargetState.init(rawValue:)) ?? .pending,
            detail: json["detail"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            connectURL: json["connect_url"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            instructions: json["instructions"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            discoveryError: json["discovery_error"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            requiredEnv: fields, launch: launch, tools: json["tools"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            display: json["display"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            summary: json["description"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}

extension ServerRequestDecoder {
    /// Methods a Desktop answers by driving its own window (the terminal pane, the in-app browser, the OS windows, a
    /// guided tour, a theme change) or for an app-level install: there is nothing to show here, the server gets
    /// "unsupported" at once and the tool carries on.
    static let desktopOnlyMethods: Set<String> = [
        "terminal.read", "preview.read", "preview.act", "window.read", "tour", "theme.apply", "display.install.sudo",
    ]

    /// The masked / typed inputs (`secret`, `sudo`, `vault.*`) and every other prompt-like request.
    static func decodePrompt(id: String, method: String, params: JSONValue) -> ServerRequest? {
        let session = params["session_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        func text(_ key: String) -> String? { params[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        func input(
            _ kind: InputRequest.Kind,
            command: String? = nil,
            envVar: String? = nil,
            prompt: String? = nil,
            subject: String? = nil
        ) -> ServerRequest {
            .input(InputRequest(
                id: id, sessionID: session, kind: kind, method: method, envVar: envVar, prompt: prompt, command: command, subject: subject
            ))
        }
        switch method {
        case "secret":
            return input(.secret, envVar: text("env_var"), prompt: text("prompt"))
        case "sudo":
            return input(.sudo, command: text("command"))
        case "vault.code":
            return input(.vaultCode, prompt: text("hint"), subject: text("site"))
        case "vault.unlock_prompt":
            return input(.vaultUnlock, subject: text("display_name") ?? text("backend"))
        case "vault.save_login":
            return input(.vaultSaveLogin, subject: text("site") ?? text("origin"))
        case _ where desktopOnlyMethods.contains(method):
            return nil
        case "theme.pick":
            return .other(OtherRequest(id: id, sessionID: session, method: method, kind: .themePick, text: nil))
        case "setup_beat":
            return .other(OtherRequest(id: id, sessionID: session, method: method, kind: .setupBeat, text: text("question")))
        default:
            // A kind a newer gateway adds: shown with the first words it carries instead of being dropped.
            let words = ["prompt", "question", "message", "description", "title", "text"].lazy.compactMap { text($0) }.first
            return .other(OtherRequest(id: id, sessionID: session, method: method, kind: .unknown, text: words))
        }
    }
}
