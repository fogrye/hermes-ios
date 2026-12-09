import Foundation

// MARK: - Discovery

/// `GET /api/status` (public). Only the fields the app uses.
public struct ServerStatus: Hashable, Sendable, Decodable {
    public var version: String?
    public var authRequired: Bool
    public var authProviders: [String]
    public var authFlows: [String]
    public var gatewayRunning: Bool?

    public init(version: String?, authRequired: Bool, authProviders: [String], authFlows: [String], gatewayRunning: Bool?) {
        self.version = version
        self.authRequired = authRequired
        self.authProviders = authProviders
        self.authFlows = authFlows
        self.gatewayRunning = gatewayRunning
    }

    enum CodingKeys: String, CodingKey {
        case version
        case authRequired = "auth_required"
        case authProviders = "auth_providers"
        case authFlows = "auth_flows"
        case gatewayRunning = "gateway_running"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        authRequired = try c.decodeIfPresent(Bool.self, forKey: .authRequired) ?? false
        authProviders = try c.decodeIfPresent([String].self, forKey: .authProviders) ?? []
        authFlows = try c.decodeIfPresent([String].self, forKey: .authFlows) ?? []
        gatewayRunning = try c.decodeIfPresent(Bool.self, forKey: .gatewayRunning)
    }
}

/// One entry of `GET /api/auth/providers`.
public struct AuthProviderInfo: Hashable, Sendable, Decodable, Identifiable {
    public var name: String
    public var displayName: String
    public var supportsPassword: Bool
    public var id: String { name }

    public init(name: String, displayName: String, supportsPassword: Bool) {
        self.name = name
        self.displayName = displayName
        self.supportsPassword = supportsPassword
    }

    enum CodingKeys: String, CodingKey {
        case name
        case displayName = "display_name"
        case supportsPassword = "supports_password"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? name
        supportsPassword = try c.decodeIfPresent(Bool.self, forKey: .supportsPassword) ?? false
    }
}

/// `GET /api/auth/me`.
public struct UserIdentity: Hashable, Sendable, Decodable {
    public var userID: String
    public var email: String?
    public var displayName: String?
    public var provider: String?

    public init(userID: String, email: String?, displayName: String?, provider: String?) {
        self.userID = userID
        self.email = email
        self.displayName = displayName
        self.provider = provider
    }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case email
        case displayName = "display_name"
        case provider
    }
}

/// `GET /api/model/info`.
public struct ModelInfo: Hashable, Sendable, Decodable {
    public var model: String?
    public var provider: String?
    public var effectiveContextLength: Int?

    public init(model: String?, provider: String?, effectiveContextLength: Int?) {
        self.model = model
        self.provider = provider
        self.effectiveContextLength = effectiveContextLength
    }

    enum CodingKeys: String, CodingKey {
        case model
        case provider
        case effectiveContextLength = "effective_context_length"
    }
}

// MARK: - Sessions

/// One row of `GET /api/sessions` / `/api/sessions/search`. `Codable` so the project tree's preview rows can be kept on
/// disk between launches.
public struct SessionSummary: Hashable, Sendable, Codable, Identifiable {
    /// Stored session id (stable; used by REST and `session.resume`).
    public var id: String
    public var title: String?
    public var preview: String?
    public var pinned: Bool
    public var archived: Bool
    public var unread: Bool
    public var hidden: Bool
    /// Has a running turn or recent activity (`is_active`).
    public var isActive: Bool
    public var messageCount: Int
    public var model: String?
    public var source: String?
    public var profile: String?
    public var isDefaultProfile: Bool
    public var startedAt: Date?
    public var lastActive: Date?
    /// The chat this one was branched from (`_branched_from`, written by `session.branch`; Desktop nests these rows under
    /// their parent). `nil` for ordinary chats, `/new` resets (`_reset_from`) and compression continuations.
    public var forkParentID: String?
    /// Where the chat runs (`cwd`), its git branch and the root of its repo, as the host last recorded them.
    public var cwd: String?
    public var gitBranch: String?
    public var gitRepoRoot: String?
    /// Search only (`/api/sessions/search`): the stretch of the matched message the server found the words in, its highlight
    /// markers (`>>>`, `<<<`) taken out, and who said it (`user`, `assistant`). Never stored: a listing carries neither.
    public var matchSnippet: String?
    public var matchRole: String?

    public init(
        id: String,
        title: String? = nil,
        preview: String? = nil,
        pinned: Bool = false,
        archived: Bool = false,
        unread: Bool = false,
        hidden: Bool = false,
        isActive: Bool = false,
        messageCount: Int = 0,
        model: String? = nil,
        source: String? = nil,
        profile: String? = nil,
        isDefaultProfile: Bool = true,
        startedAt: Date? = nil,
        lastActive: Date? = nil,
        forkParentID: String? = nil,
        cwd: String? = nil,
        gitBranch: String? = nil,
        gitRepoRoot: String? = nil,
        matchSnippet: String? = nil,
        matchRole: String? = nil
    ) {
        self.id = id
        self.title = title
        self.preview = preview
        self.pinned = pinned
        self.archived = archived
        self.unread = unread
        self.hidden = hidden
        self.isActive = isActive
        self.messageCount = messageCount
        self.model = model
        self.source = source
        self.profile = profile
        self.isDefaultProfile = isDefaultProfile
        self.startedAt = startedAt
        self.lastActive = lastActive
        self.forkParentID = forkParentID
        self.cwd = cwd
        self.gitBranch = gitBranch
        self.gitRepoRoot = gitRepoRoot
        self.matchSnippet = matchSnippet
        self.matchRole = matchRole
    }

    enum CodingKeys: String, CodingKey {
        case id, title, preview, pinned, archived, unread, hidden, model, source, profile
        case isActive = "is_active"
        case messageCount = "message_count"
        case isDefaultProfile = "is_default_profile"
        case startedAt = "started_at"
        case lastActive = "last_active"
        case lastActivityAt = "last_activity_at"
        case sessionID = "session_id"
        case branchedFrom = "_branched_from"
        case resetFrom = "_reset_from"
        case cwd
        case gitBranch = "git_branch"
        case gitRepoRoot = "git_repo_root"
        case snippet, role
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .id) {
            self.id = id
        } else {
            id = try c.decode(String.self, forKey: .sessionID)
        }
        title = try c.decodeIfPresent(String.self, forKey: .title).flatMap { $0.isEmpty ? nil : $0 }
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        pinned = c.flexibleBool(.pinned)
        archived = c.flexibleBool(.archived)
        unread = c.flexibleBool(.unread)
        hidden = c.flexibleBool(.hidden)
        isActive = c.flexibleBool(.isActive)
        messageCount = (try? c.decodeIfPresent(Int.self, forKey: .messageCount)) ?? 0
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        profile = ProfileScope.normalized(try? c.decodeIfPresent(String.self, forKey: .profile))
        isDefaultProfile = (try? c.decodeIfPresent(Bool.self, forKey: .isDefaultProfile)) ?? true
        startedAt = c.unixDate(.startedAt)
        lastActive = c.unixDate(.lastActive) ?? c.unixDate(.lastActivityAt) ?? startedAt
        let branched = (try? c.decodeIfPresent(String.self, forKey: .branchedFrom))?.trimmingCharacters(in: .whitespaces)
        let reset = (try? c.decodeIfPresent(String.self, forKey: .resetFrom))?.trimmingCharacters(in: .whitespaces)
        // A row stamped as a reset is a new conversation, never a fork (Desktop's `forkParentId`).
        forkParentID = (reset ?? "").isEmpty && !(branched ?? "").isEmpty ? branched : nil
        cwd = (try? c.decodeIfPresent(String.self, forKey: .cwd))?.nonEmptyTrimmed
        gitBranch = (try? c.decodeIfPresent(String.self, forKey: .gitBranch))?.nonEmptyTrimmed
        gitRepoRoot = (try? c.decodeIfPresent(String.self, forKey: .gitRepoRoot))?.nonEmptyTrimmed
        matchSnippet = (try? c.decodeIfPresent(String.self, forKey: .snippet)).flatMap(Self.cleanSnippet)
        matchRole = (try? c.decodeIfPresent(String.self, forKey: .role))?.nonEmptyTrimmed
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(preview, forKey: .preview)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(archived, forKey: .archived)
        try c.encode(unread, forKey: .unread)
        try c.encode(hidden, forKey: .hidden)
        try c.encode(isActive, forKey: .isActive)
        try c.encode(messageCount, forKey: .messageCount)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(profile, forKey: .profile)
        try c.encode(isDefaultProfile, forKey: .isDefaultProfile)
        try c.encodeIfPresent(startedAt?.timeIntervalSince1970, forKey: .startedAt)
        try c.encodeIfPresent(lastActive?.timeIntervalSince1970, forKey: .lastActive)
        try c.encodeIfPresent(forkParentID, forKey: .branchedFrom)
        try c.encodeIfPresent(cwd, forKey: .cwd)
        try c.encodeIfPresent(gitBranch, forKey: .gitBranch)
        try c.encodeIfPresent(gitRepoRoot, forKey: .gitRepoRoot)
    }

    /// The same chat without what a search said about it (what is opened, pinned, renamed… never carries it).
    public var withoutSearchMatch: Self {
        guard matchSnippet != nil || matchRole != nil else { return self }
        var plain = self
        plain.matchSnippet = nil
        plain.matchRole = nil
        return plain
    }

    /// The server's snippet as plain text: SQLite's highlight delimiters out (Desktop strips them the same way), white space
    /// collapsed; `nil` when nothing is left.
    static func cleanSnippet(_ raw: String) -> String? {
        let plain = raw.replacingOccurrences(of: ">>>", with: "").replacingOccurrences(of: "<<<", with: "")
        return plain.split(whereSeparator: \.isWhitespace).joined(separator: " ").nonEmptyTrimmed
    }
}

public struct SessionPage: Hashable, Sendable {
    public var sessions: [SessionSummary]
    public var total: Int

    public init(sessions: [SessionSummary], total: Int) {
        self.sessions = sessions
        self.total = total
    }
}

/// `GET /api/sessions/{id}/mutation-snapshot` — the fence every PATCH/DELETE must carry.
public struct MutationSnapshot: Hashable, Sendable, Decodable {
    public var exists: Bool
    public var runtimeRevision: Int
    public var runtimeGeneration: Int

    public init(exists: Bool, runtimeRevision: Int, runtimeGeneration: Int) {
        self.exists = exists
        self.runtimeRevision = runtimeRevision
        self.runtimeGeneration = runtimeGeneration
    }

    enum CodingKeys: String, CodingKey {
        case exists
        case runtimeRevision = "runtime_revision"
        case runtimeGeneration = "runtime_generation"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exists = (try? c.decodeIfPresent(Bool.self, forKey: .exists)) ?? true
        runtimeRevision = (try? c.decodeIfPresent(Int.self, forKey: .runtimeRevision)) ?? 0
        runtimeGeneration = (try? c.decodeIfPresent(Int.self, forKey: .runtimeGeneration)) ?? 0
    }
}

// MARK: - Transcript rows

/// A tool call announced by an assistant row.
public struct RawToolCall: Hashable, Sendable {
    public var id: String
    public var name: String
    /// Raw JSON text of the arguments as the model produced them.
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// One stored row of `GET /api/sessions/{id}/messages`.
public struct RawMessage: Hashable, Sendable, Decodable {
    public enum Role: String, Sendable, Hashable {
        case user, assistant, tool, system
    }

    public var rowID: Int?
    public var role: Role
    public var content: String
    public var toolCalls: [RawToolCall]
    public var toolCallID: String?
    public var toolName: String?
    public var timestamp: Date?
    public var reasoning: String?
    public var finishReason: String?
    public var displayKind: String?
    /// A `write_file` / `patch` row's rendered diff (`display_metadata.tool_result_metadata.inline_diff`: an ANSI-coloured
    /// unified diff the gateway stored with the row), when it had one.
    public var inlineDiff: String?
    /// `display_metadata.interrupted`: the gateway marks the last row of a turn that was stopped (the partial reply, or the
    /// empty row that closes a turn stopped in a tool), so a reopened chat still says the turn was stopped.
    public var interrupted: Bool

    public init(
        rowID: Int?,
        role: Role,
        content: String,
        toolCalls: [RawToolCall] = [],
        toolCallID: String? = nil,
        toolName: String? = nil,
        timestamp: Date? = nil,
        reasoning: String? = nil,
        finishReason: String? = nil,
        displayKind: String? = nil,
        inlineDiff: String? = nil,
        interrupted: Bool = false
    ) {
        self.rowID = rowID
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.timestamp = timestamp
        self.reasoning = reasoning
        self.finishReason = finishReason
        self.displayKind = displayKind
        self.inlineDiff = inlineDiff
        self.interrupted = interrupted
    }

    enum CodingKeys: String, CodingKey {
        case id, role, content, timestamp, reasoning
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
        case toolName = "tool_name"
        case finishReason = "finish_reason"
        case displayKind = "display_kind"
        case displayMetadata = "display_metadata"
    }

    private struct WireToolCall: Decodable {
        struct Function: Decodable {
            var name: String?
            var arguments: JSONValue?
        }

        var id: String?
        var function: Function?
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rowID = try? c.decodeIfPresent(Int.self, forKey: .id)
        let roleText = try c.decode(String.self, forKey: .role)
        role = Role(rawValue: roleText) ?? .system
        switch try c.decodeIfPresent(JSONValue.self, forKey: .content) {
        case let .string(text)?: content = text
        case nil, .null?: content = ""
        case let other?: content = other.prettyPrinted()
        }
        let wireCalls = (try? c.decodeIfPresent([WireToolCall].self, forKey: .toolCalls)) ?? []
        toolCalls = wireCalls.compactMap { call in
            guard let id = call.id, let name = call.function?.name else { return nil }
            let arguments: String
            switch call.function?.arguments {
            case let .string(text)?: arguments = text
            case let value?: arguments = value.prettyPrinted()
            case nil: arguments = "{}"
            }
            return RawToolCall(id: id, name: name, arguments: arguments)
        }
        toolCallID = try? c.decodeIfPresent(String.self, forKey: .toolCallID)
        toolName = try? c.decodeIfPresent(String.self, forKey: .toolName)
        timestamp = c.unixDate(.timestamp)
        reasoning = (try? c.decodeIfPresent(String.self, forKey: .reasoning)).flatMap { $0.isEmpty ? nil : $0 }
        finishReason = try? c.decodeIfPresent(String.self, forKey: .finishReason)
        displayKind = try? c.decodeIfPresent(String.self, forKey: .displayKind)
        let metadata = try? c.decodeIfPresent(JSONValue.self, forKey: .displayMetadata)
        inlineDiff = metadata?["tool_result_metadata"]?["inline_diff"]?
            .stringValue.flatMap { $0.isEmpty ? nil : $0 }
        // The REST rows carry the metadata as an object; a row stored raw carries it as JSON text (Desktop reads both).
        let flags = metadata?.stringValue.flatMap(JSONValue.parse) ?? metadata
        interrupted = flags?["interrupted"]?.boolValue == true
    }
}

extension KeyedDecodingContainer {
    /// Bools that the server sometimes sends as 0/1 integers or as "true"/"false" strings.
    func flexibleBool(_ key: Key) -> Bool {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return ["true", "1", "yes"].contains(value.lowercased()) }
        return false
    }

    /// Unix-seconds timestamps (fractional).
    func unixDate(_ key: Key) -> Date? {
        guard let seconds = try? decodeIfPresent(Double.self, forKey: key), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
