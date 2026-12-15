import Foundation
import HermesCore

/// The words of the connection, input and other-request cards, shared by the cards, the transcript's answered notes, the
/// Live Activity and the chat list. Nothing here ever carries what the user types, and a credential prompt is worded
/// without its variable or site where it would leave the chat (the activity and notifications use `summary`).
nonisolated enum PromptCopy {
    // MARK: Connection operation

    /// "Enable MCP server", "Install MCP servers", "Connect account", "Install plugin", …
    static func title(of operation: ConnectionRequest) -> String {
        if operation.isDirectory { return "Connect your apps" }
        let plural = operation.targets.count > 1
        let kinds = Set(operation.targets.map(\.kind))
        let noun: String
        switch kinds.count == 1 ? kinds.first ?? "mcp" : "mcp" {
        case "plugin": noun = plural ? "plugins" : "plugin"
        case "skill": noun = plural ? "skills" : "skill"
        case "connector": noun = plural ? "accounts" : "account"
        default: noun = plural ? "MCP servers" : "MCP server"
        }
        return "\(verb(of: operation.action)) \(noun)"
    }

    /// The row button's word for an action.
    static func verb(of action: String) -> String {
        switch action {
        case "install": "Install"
        case "enable": "Enable"
        case "authorize": "Authorize"
        case "reconnect": "Reconnect"
        case "connect": "Connect"
        default: "Approve"
        }
    }

    /// "Enabled linear" for a row that finished.
    static func done(_ target: ConnectionTarget) -> String {
        switch target.action {
        case "install": "Installed \(target.name)"
        case "enable": "Enabled \(target.name)"
        case "authorize": "Authorized \(target.name)"
        default: "Connected \(target.name)"
        }
    }

    /// The one line the transcript keeps once the operation settled.
    static func settledSummary(of operation: ConnectionRequest) -> (symbol: String, text: String) {
        let parts = operation.targets.map { target -> String in
            switch target.state {
            case .connected: done(target)
            case .skipped: "Skipped \(target.name)"
            default: "\(target.name) not set up"
            }
        }
        let allDone = operation.targets.allSatisfy { $0.state == .connected }
        let anyFailed = operation.targets.contains { $0.state != .connected && $0.state != .skipped }
        return (allDone ? "checkmark.circle" : anyFailed ? "xmark.circle" : "forward.circle", parts.joined(separator: " · "))
    }

    static func toolCount(_ count: Int) -> String { count == 1 ? "1 tool" : "\(count) tools" }

    // MARK: Inputs

    static func title(of request: InputRequest) -> String {
        switch request.kind {
        case .secret: "Hermes needs a value"
        case .sudo: "Hermes needs your password"
        case .vaultCode: "Hermes needs a code"
        case .vaultUnlock: "Unlock your password manager"
        case .vaultSaveLogin: "Save a login"
        }
    }

    // MARK: Others

    static func title(of request: OtherRequest) -> String {
        switch request.kind {
        case .themePick: "Pick a look"
        case .setupBeat: "Hermes has a question"
        case .unknown: "Hermes needs your input"
        }
    }

    // MARK: Anywhere outside the chat (the activity, the chats list)

    /// What a Lock Screen card or a banner says about a request, without anything sensitive.
    static func summary(of request: ServerRequest) -> String {
        switch request {
        case let .approval(approval): approval.description.isEmpty ? approval.command : approval.description
        case let .clarify(clarify): clarify.questions.first?.question ?? "Hermes has a question for you."
        case let .connection(operation):
            operation.isDirectory ? title(of: operation) : "\(title(of: operation)): \(operation.targets.map(\.name).joined(separator: ", "))"
        case let .input(input):
            switch input.kind {
            case .secret: "Hermes needs a value to continue."
            case .sudo: "Hermes needs your password to continue."
            case .vaultCode: "Hermes needs a one-time code."
            case .vaultUnlock: "Hermes needs to unlock your password manager."
            case .vaultSaveLogin: "Hermes wants to save a login."
            }
        case let .other(other):
            // A kind the app does not know may carry anything (a code, a password hint): the Lock Screen gets a fixed sentence.
            other.kind == .unknown ? "Hermes has a request for you." : other.text ?? "Hermes has a request for you."
        }
    }

    /// What an approval asks, as a short phrase that completes "Hermes wants to …" when it is read aloud: the command's first
    /// line (cut at a word), or the tool, then the server's description when there is one.
    static func spokenSummary(of approval: ApprovalRequest) -> String {
        let description = approval.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let tool = approval.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pluginSuffix = "> (plugin approval rule)"
        let isPluginRule = tool.isEmpty && approval.command.hasPrefix("<") && approval.command.hasSuffix(pluginSuffix)
        let pluginTool = isPluginRule ? String(approval.command.dropFirst().dropLast(pluginSuffix.count)) : ""
        let first = approval.command.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        var line = first.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") } ?? ""
        if line.count > Self.spokenCommandLimit {
            let cut = line.prefix(Self.spokenCommandLimit)
            line = String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut)
        }
        let action: String
        if isPluginRule, !pluginTool.isEmpty {
            action = "use \(pluginTool)"
        } else if !line.isEmpty {
            action = "run the command \(line)"
        } else if !tool.isEmpty {
            action = "use \(tool)"
        } else {
            return description.isEmpty ? "continue" : description
        }
        return description.isEmpty ? action : "\(action) (\(description))"
    }

    /// The longest command line read aloud.
    nonisolated static let spokenCommandLimit = 80
}
