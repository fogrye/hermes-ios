import Foundation

// The prompts of the gateway other than an approval or a clarify question: the connection card ("enable / install /
// authorize an MCP server", connector sign-in, catalog installs), masked inputs (a secret value, the sudo password, vault
// prompts) and every other server request a Desktop answers with a card of its own. They share the request-card plumbing
// with `ApprovalRequest` and `ClarifyRequest` (`ServerRequest`).

// MARK: - Connection operation (`connection.request` / `connection.update` → `connection.respond`)

public enum ConnectionTargetState: String, Hashable, Sendable {
    case pending, initiated, connected, skipped, failed, expired
    case notConnected = "not_connected"

    /// Desktop's `CONNECTOR_CARD_PHASES[state].resolved`: the row needs nothing more from the user.
    public var isResolved: Bool { self == .connected || self == .skipped }
}

/// One credential an MCP install still needs (`required_env`).
public struct ConnectionEnvField: Hashable, Sendable, Identifiable {
    public var name: String
    public var prompt: String?
    public var isRequired: Bool
    public var isSecret: Bool
    public var defaultValue: String

    public var id: String { name }

    public init(name: String, prompt: String? = nil, isRequired: Bool = false, isSecret: Bool = false, defaultValue: String = "") {
        self.name = name
        self.prompt = prompt
        self.isRequired = isRequired
        self.isSecret = isSecret
        self.defaultValue = defaultValue
    }
}

/// What an MCP row will run (a command line) or contact (a URL): scrubbed display text, never env values.
public struct ConnectionLaunch: Hashable, Sendable {
    public var isRemote: Bool
    public var target: String
    public var env: [String]
    public var cwd: String?

    public init(isRemote: Bool, target: String, env: [String] = [], cwd: String? = nil) {
        self.isRemote = isRemote
        self.target = target
        self.env = env
        self.cwd = cwd
    }
}

public struct ConnectionTarget: Hashable, Sendable, Identifiable {
    public var name: String
    /// `mcp`, `connector`, `plugin` or `skill`; anything newer reads as an MCP row (Desktop does the same).
    public var kind: String
    /// `install`, `enable`, `authorize`, `connect` or `reconnect`.
    public var action: String
    public var state: ConnectionTargetState
    public var detail: String?
    /// The sign-in link the backend already minted.
    public var connectURL: String?
    public var instructions: String?
    public var discoveryError: String?
    public var requiredEnv: [ConnectionEnvField]
    public var launch: ConnectionLaunch?
    public var tools: [String]
    /// Catalog rows (`plugin` / `skill`): the title and the one-line description.
    public var display: String?
    public var summary: String?

    public var id: String { name }

    public init(
        name: String,
        kind: String = "mcp",
        action: String = "enable",
        state: ConnectionTargetState = .pending,
        detail: String? = nil,
        connectURL: String? = nil,
        instructions: String? = nil,
        discoveryError: String? = nil,
        requiredEnv: [ConnectionEnvField] = [],
        launch: ConnectionLaunch? = nil,
        tools: [String] = [],
        display: String? = nil,
        summary: String? = nil
    ) {
        self.name = name
        self.kind = kind
        self.action = action
        self.state = state
        self.detail = detail
        self.connectURL = connectURL
        self.instructions = instructions
        self.discoveryError = discoveryError
        self.requiredEnv = requiredEnv
        self.launch = launch
        self.tools = tools
        self.display = display
        self.summary = summary
    }

    /// This row as a newer frame of the same operation reports it: a field the frame leaves out keeps its value.
    func updated(by live: Self) -> Self {
        var result = live
        result.display = live.display ?? display
        result.summary = live.summary ?? summary
        result.launch = live.launch ?? launch
        result.detail = live.detail ?? detail
        result.connectURL = live.connectURL ?? connectURL
        result.instructions = live.instructions ?? instructions
        if live.requiredEnv.isEmpty { result.requiredEnv = requiredEnv }
        if live.tools.isEmpty { result.tools = tools }
        return result
    }
}

/// The session's open connection operation. `id` is the operation id (`op_id`); an update of the same operation carries a
/// higher `seq`.
public struct ConnectionRequest: Hashable, Sendable {
    public var opID: String
    public var sessionID: String?
    public var seq: Int
    /// Unix seconds; the server settles the operation then.
    public var deadlineAt: Double
    /// The model's id for the call that opened the operation (the tool row the card belongs to); `nil` on an update.
    public var toolCallID: String?
    public var targets: [ConnectionTarget]
    public var isSettled: Bool
    /// `manage_connections display`: the connector directory card (no targets): answered on Desktop.
    public var isDirectory: Bool

    public var id: String { opID }

    public init(
        opID: String,
        sessionID: String?,
        seq: Int,
        deadlineAt: Double = 0,
        toolCallID: String? = nil,
        targets: [ConnectionTarget],
        isSettled: Bool = false,
        isDirectory: Bool = false
    ) {
        self.opID = opID
        self.sessionID = sessionID
        self.seq = seq
        self.deadlineAt = deadlineAt
        self.toolCallID = toolCallID
        self.targets = targets
        self.isSettled = isSettled
        self.isDirectory = isDirectory
    }

    /// Every row is resolved: the card has nothing left to ask.
    public var allResolved: Bool { targets.allSatisfy { $0.state.isResolved } }

    /// The operation's action as the card words it (`enable` unless its first row says otherwise).
    public var action: String { targets.first?.action ?? "enable" }

    /// This request with the newer frame `update` of the same operation applied; `nil` when the frame is not newer.
    public func updated(by update: Self) -> Self? {
        guard update.opID == opID, update.seq > seq else { return nil }
        var result = self
        result.seq = update.seq
        if update.deadlineAt > 0 { result.deadlineAt = update.deadlineAt }
        result.isSettled = update.isSettled
        result.toolCallID = update.toolCallID ?? toolCallID
        result.sessionID = update.sessionID ?? sessionID
        let known = Dictionary(targets.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        result.targets = update.targets.map { live in known[live.name].map { $0.updated(by: live) } ?? live }
        return result
    }
}

/// The answer the connection card sends (`connection.respond` `result`).
public struct ConnectionAnswer: Hashable, Sendable {
    public struct Target: Hashable, Sendable {
        public var name: String
        public var isApproved: Bool
        /// The credential values an install asked for (`required_env`).
        public var env: [String: String]?

        public init(name: String, isApproved: Bool, env: [String: String]? = nil) {
            self.name = name
            self.isApproved = isApproved
            self.env = env
        }
    }

    public var targets: [Target]
    /// "Continue": end the operation now with whatever is unresolved.
    public var endsOperation: Bool

    public init(targets: [Target] = [], endsOperation: Bool = false) {
        self.targets = targets
        self.endsOperation = endsOperation
    }

    public static func approve(_ name: String, env: [String: String]? = nil) -> Self {
        Self(targets: [Target(name: name, isApproved: true, env: env)])
    }

    public static func skip(_ name: String) -> Self {
        Self(targets: [Target(name: name, isApproved: false)])
    }

    public static let finish = Self(endsOperation: true)
}

// MARK: - Masked and typed inputs (`secret`, `sudo`, `vault.*`)

public struct InputRequest: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// `secret`: the value of a named environment variable (an API key a skill needs).
        case secret
        /// `sudo`: the password of the terminal tool's `sudo` command.
        case sudo
        /// `vault.code`: a one-time / two-factor code the user reads from a device.
        case vaultCode
        /// `vault.unlock_prompt`: the master password of an external password manager.
        case vaultUnlock
        /// `vault.save_login`: a login for a site (identifier and password) to store.
        case vaultSaveLogin
    }

    /// JSON-RPC id (`srq-…`) to answer.
    public var id: String
    public var sessionID: String?
    public var kind: Kind
    /// The wire method (`secret`, `sudo`, `vault.code`, …).
    public var method: String
    /// The variable name of a `secret`.
    public var envVar: String?
    /// The server's own words (`secret`'s `prompt`, a `vault.code` `hint`).
    public var prompt: String?
    /// The (redacted) command a `sudo` password is for.
    public var command: String?
    /// The site of a vault prompt; the password manager of an unlock.
    public var subject: String?

    public init(
        id: String,
        sessionID: String?,
        kind: Kind,
        method: String,
        envVar: String? = nil,
        prompt: String? = nil,
        command: String? = nil,
        subject: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.method = method
        self.envVar = envVar
        self.prompt = prompt
        self.command = command
        self.subject = subject
    }

    /// What is typed is a credential: the field is masked and no copy of it leaves the card (not even in a notification).
    public var isMasked: Bool { kind != .vaultCode }
}

// MARK: - Every other request (a picker card, an onboarding beat, a kind a newer gateway adds)

public struct OtherRequest: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// `theme.pick`: an accent or layout picker the Desktop shows.
        case themePick
        /// `setup_beat`: one card of the onboarding chat.
        case setupBeat
        /// A method this app does not know.
        case unknown
    }

    public var id: String
    public var sessionID: String?
    public var method: String
    public var kind: Kind
    /// The first piece of the request's own words the app could find (`prompt`, `question`, `message`, …).
    public var text: String?

    public init(id: String, sessionID: String?, method: String, kind: Kind, text: String? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.method = method
        self.kind = kind
        self.text = text
    }
}
