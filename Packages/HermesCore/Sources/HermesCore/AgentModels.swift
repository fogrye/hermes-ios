import Foundation

// Agents are Hermes profiles: own model, skills, toolsets, instructions (SOUL.md) and look (`ui_meta["hermes-bots"]`).
// These are the wire shapes of `profiles.describe` / `profiles.configure` / `profiles.create` and `GET /api/skills`.

/// One installed skill of a profile as `profiles.describe` reports it.
public struct ProfileSkillState: Hashable, Sendable, Decodable {
    public var name: String
    public var enabled: Bool

    public init(name: String, enabled: Bool) {
        self.name = name
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case name, enabled }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
}

/// A toolset (group of tools) a profile can switch on or off.
public struct ProfileToolset: Hashable, Sendable, Decodable, Identifiable {
    public var name: String
    public var label: String
    public var description: String
    public var toolCount: Int
    public var enabled: Bool

    public var id: String { name }

    public init(name: String, label: String? = nil, description: String = "", toolCount: Int = 0, enabled: Bool = true) {
        self.name = name
        self.label = label ?? name
        self.description = description
        self.toolCount = toolCount
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case name, label, description, enabled
        case toolCount = "tool_count"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)).flatMap { $0.isEmpty ? nil : $0 } ?? name
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        toolCount = (try? c.decodeIfPresent(Int.self, forKey: .toolCount)) ?? 0
        enabled = c.flexibleBool(.enabled)
    }
}

/// An MCP server configured for a profile.
public struct ProfileMCPServer: Hashable, Sendable, Decodable, Identifiable {
    public var name: String
    public var enabled: Bool
    public var transport: String

    public var id: String { name }

    public init(name: String, enabled: Bool = true, transport: String = "stdio") {
        self.name = name
        self.enabled = enabled
        self.transport = transport
    }

    enum CodingKeys: String, CodingKey { case name, enabled, transport }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        enabled = c.flexibleBool(.enabled)
        transport = (try? c.decodeIfPresent(String.self, forKey: .transport)) ?? "stdio"
    }
}

/// `profiles.describe`: everything an agent's page shows.
public struct ProfileDescription: Hashable, Sendable, Decodable {
    public var name: String
    public var description: String
    /// SOUL.md, the agent's instructions.
    public var soul: String
    /// The profile's pinned model (`""` = none pinned: it inherits the host's).
    public var modelProvider: String
    public var model: String
    public var skills: [ProfileSkillState]
    public var toolsets: [ProfileToolset]
    /// A toolset selection is stored for the profile (otherwise the platform default applies).
    public var toolsetsPinned: Bool
    public var mcpServers: [ProfileMCPServer]

    public init(
        name: String,
        description: String = "",
        soul: String = "",
        modelProvider: String = "",
        model: String = "",
        skills: [ProfileSkillState] = [],
        toolsets: [ProfileToolset] = [],
        toolsetsPinned: Bool = false,
        mcpServers: [ProfileMCPServer] = []
    ) {
        self.name = name
        self.description = description
        self.soul = soul
        self.modelProvider = modelProvider
        self.model = model
        self.skills = skills
        self.toolsets = toolsets
        self.toolsetsPinned = toolsetsPinned
        self.mcpServers = mcpServers
    }

    enum CodingKeys: String, CodingKey {
        case name, description, soul, model, skills, toolsets
        case toolsetsPinned = "toolsets_pinned"
        case mcpServers = "mcp_servers"
    }

    private struct ModelPin: Decodable {
        var provider: String?
        var `default`: String?
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        soul = (try? c.decodeIfPresent(String.self, forKey: .soul)) ?? ""
        let pin = try? c.decodeIfPresent(ModelPin.self, forKey: .model)
        modelProvider = pin?.provider ?? ""
        model = pin?.default ?? ""
        skills = (try? c.decodeIfPresent([ProfileSkillState].self, forKey: .skills)) ?? []
        toolsets = (try? c.decodeIfPresent([ProfileToolset].self, forKey: .toolsets)) ?? []
        toolsetsPinned = c.flexibleBool(.toolsetsPinned)
        mcpServers = (try? c.decodeIfPresent([ProfileMCPServer].self, forKey: .mcpServers)) ?? []
    }

    /// Names of the skills switched off.
    public var disabledSkills: Set<String> { Set(skills.filter { !$0.enabled }.map(\.name)) }
}

/// One row of `GET /api/skills?profile=`.
public struct SkillInfo: Hashable, Sendable, Decodable, Identifiable {
    public var name: String
    public var description: String
    public var category: String
    public var enabled: Bool

    public var id: String { name }

    public init(name: String, description: String = "", category: String = "", enabled: Bool = true) {
        self.name = name
        self.description = description
        self.category = category
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case name, description, category, enabled }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        category = (try? c.decodeIfPresent(String.self, forKey: .category)) ?? ""
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
}

/// What one `profiles.configure` call changes; every section is optional and applied independently.
public struct ProfileChanges: Hashable, Sendable {
    public var soul: String?
    public var description: String?
    /// The profile's default model. A guarded model answers `confirmMessage` until `confirmExpensiveModel` is set.
    public var model: ModelSelection?
    public var confirmExpensiveModel = false
    /// Replaces the set of disabled skills.
    public var disabledSkills: [String]?
    /// Replaces the set of enabled toolsets (an empty list clears the selection).
    public var enabledToolsets: [String]?
    public var enabledMCPServers: [String]?
    /// Top-level `ui_meta` keys to replace as a whole (`nil` value deletes the key).
    public var uiMeta: [String: JSONValue]?
    /// Per-key revisions the write expects (compare-and-set); a mismatch rejects the whole `ui_meta` write.
    public var uiMetaExpectedRevisions: [String: Int]?

    public init(
        soul: String? = nil,
        description: String? = nil,
        model: ModelSelection? = nil,
        confirmExpensiveModel: Bool = false,
        disabledSkills: [String]? = nil,
        enabledToolsets: [String]? = nil,
        enabledMCPServers: [String]? = nil,
        uiMeta: [String: JSONValue]? = nil,
        uiMetaExpectedRevisions: [String: Int]? = nil
    ) {
        self.soul = soul
        self.description = description
        self.model = model
        self.confirmExpensiveModel = confirmExpensiveModel
        self.disabledSkills = disabledSkills
        self.enabledToolsets = enabledToolsets
        self.enabledMCPServers = enabledMCPServers
        self.uiMeta = uiMeta
        self.uiMetaExpectedRevisions = uiMetaExpectedRevisions
    }
}

/// `profiles.configure` result. Sections fail independently: read `applied`, not just `ok`.
public struct ProfileConfigureResult: Hashable, Sendable {
    /// Which sections landed (`nil`: the section was not part of the request).
    public struct Applied: Hashable, Sendable {
        public var soul: Bool?
        public var description: Bool?
        public var model: Bool?
        public var skills: Bool?
        public var toolsets: Bool?
        public var mcpServers: Bool?
        public var uiMeta: Bool?
        /// Keys whose revision no longer matched, with the revision the server holds now.
        public var uiMetaConflicts: [String: Int]
        /// Revisions after the write (or the current ones after a conflict).
        public var uiMetaRevisions: [String: Int]

        public init(
            soul: Bool? = nil,
            description: Bool? = nil,
            model: Bool? = nil,
            skills: Bool? = nil,
            toolsets: Bool? = nil,
            mcpServers: Bool? = nil,
            uiMeta: Bool? = nil,
            uiMetaConflicts: [String: Int] = [:],
            uiMetaRevisions: [String: Int] = [:]
        ) {
            self.soul = soul
            self.description = description
            self.model = model
            self.skills = skills
            self.toolsets = toolsets
            self.mcpServers = mcpServers
            self.uiMeta = uiMeta
            self.uiMetaConflicts = uiMetaConflicts
            self.uiMetaRevisions = uiMetaRevisions
        }

        /// True when no requested section reported a failure.
        public var allLanded: Bool {
            [soul, description, model, skills, toolsets, mcpServers, uiMeta].allSatisfy { $0 != false }
        }
    }

    public var ok: Bool
    public var applied: Applied
    /// Set when a guarded model was NOT written: resend with the confirmation flag after the user agreed.
    public var confirmMessage: String?

    public init(ok: Bool, applied: Applied, confirmMessage: String? = nil) {
        self.ok = ok
        self.applied = applied
        self.confirmMessage = confirmMessage
    }

    public init(result: JSONValue) {
        let applied = result["applied"]
        func flag(_ key: String) -> Bool? { applied?[key]?.boolValue }
        func numbers(_ value: JSONValue?) -> [String: Int] {
            (value?.objectValue ?? [:]).compactMapValues { $0.intValue }
        }
        let conflicts = (applied?["ui_meta_conflicts"]?.objectValue ?? [:]).compactMapValues { $0["actual"]?.intValue }
        let confirmRequired = result["confirm_required"]?.boolValue == true
        self.init(
            ok: result["ok"]?.boolValue ?? false,
            applied: Applied(
                soul: flag("soul"), description: flag("description"), model: flag("model"), skills: flag("skills"),
                toolsets: flag("toolsets"), mcpServers: flag("mcp_servers"), uiMeta: flag("ui_meta"),
                uiMetaConflicts: conflicts, uiMetaRevisions: numbers(applied?["ui_meta_revisions"])
            ),
            confirmMessage: confirmRequired ? (result["confirm_message"]?.stringValue ?? "") : nil
        )
    }
}

/// Everything `profiles.create` accepts.
public struct NewProfile: Hashable, Sendable {
    /// The handle: lowercase letters, digits, `-` and `_`.
    public var name: String
    public var description: String
    /// Copy this profile's config, skills, instructions and memory (`nil`: a fresh agent).
    public var cloneFrom: String?
    public var noSkills: Bool
    public var soul: String?
    public var model: ModelSelection?
    /// Copy the host's API keys into the new profile (the server's default).
    public var mirrorCredentials: Bool

    public init(
        name: String,
        description: String = "",
        cloneFrom: String? = nil,
        noSkills: Bool = false,
        soul: String? = nil,
        model: ModelSelection? = nil,
        mirrorCredentials: Bool = true
    ) {
        self.name = name
        self.description = description
        self.cloneFrom = cloneFrom
        self.noSkills = noSkills
        self.soul = soul
        self.model = model
        self.mirrorCredentials = mirrorCredentials
    }
}

/// `profiles.create` result.
public struct ProfileCreation: Hashable, Sendable {
    public var name: String
    public var soulWritten: Bool
    public var modelSet: Bool

    public init(name: String, soulWritten: Bool = false, modelSet: Bool = false) {
        self.name = name
        self.soulWritten = soulWritten
        self.modelSet = modelSet
    }
}

/// `DELETE /api/profiles/{name}`. A running backend may need a moment to let go of the directory
/// (`settlement_pending`): the agent counts as deleted either way.
public struct ProfileDeletion: Hashable, Sendable {
    public var settlementPending: Bool

    public init(settlementPending: Bool = false) {
        self.settlementPending = settlementPending
    }
}

/// The handle rules of a new agent.
public enum AgentHandle {
    /// Names Hermes refuses (they collide with the installation or common system binaries).
    public static let reserved: Set<String> = ["hermes", "default", "test", "tmp", "root", "sudo"]
    public static let maxLength = 64

    public enum Problem: Hashable, Sendable {
        case empty
        case invalidCharacters
        case tooLong
        case reserved
        case taken
    }

    /// `name` as typed → the handle it would become: trimmed and lowercased, spaces to hyphens.
    public static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "-")
    }

    /// Why `handle` cannot be used (`taken` when it is in `existing`), `nil` when it can.
    public static func problem(with handle: String, existing: [String] = []) -> Problem? {
        if handle.isEmpty { return .empty }
        if handle.count > maxLength { return .tooLong }
        guard let first = handle.unicodeScalars.first, Self.isAlphanumeric(first),
              handle.unicodeScalars.allSatisfy({ isAlphanumeric($0) || $0 == "-" || $0 == "_" })
        else { return .invalidCharacters }
        if reserved.contains(handle) { return .reserved }
        if existing.contains(handle) { return .taken }
        return nil
    }

    /// A handle suggested by a title: lowercase letters and digits, runs of anything else become one hyphen.
    public static func suggestedHandle(from title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var result = ""
        for scalar in folded.unicodeScalars {
            if isAlphanumeric(scalar) || scalar == "_" {
                result.unicodeScalars.append(scalar)
            } else if !result.hasSuffix("-") {
                result.append("-")
            }
        }
        return String(result.trimmingCharacters(in: CharacterSet(charactersIn: "-_")).prefix(maxLength))
    }

    /// "Scout" → "Scout Copy".
    public static func duplicateTitle(of title: String) -> String { "\(title) Copy" }

    /// The first free "<base>-2", "-3", … (the base is cut, never the suffix, to stay within the length limit).
    public static func duplicateName(of base: String, existing: [String]) -> String? {
        for number in 2..<100 {
            let suffix = "-\(number)"
            let candidate = String(base.prefix(maxLength - suffix.count)) + suffix
            if !existing.contains(candidate) { return candidate }
        }
        return nil
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }
}

/// The look of an agent, `ui_meta["hermes-bots"]`: merged into what the server holds, never replacing keys other
/// clients wrote.
public enum BotMetaDocument {
    /// Keys that never travel in `ui_meta`: the avatar image goes through `profiles.set_asset`, `chat` and `pet`
    /// are local to the Desktop that wrote them.
    private static let stripped: Set<String> = ["image", "chat", "pet"]

    /// `existing` (the server's current `hermes-bots` object) with `changes` applied (`.null` removes a key).
    public static func merged(existing: JSONValue?, changes: [String: JSONValue]) -> JSONValue {
        var object = existing?.objectValue ?? [:]
        for key in stripped { object[key] = nil }
        for (key, value) in changes where !stripped.contains(key) {
            if case .null = value { object[key] = nil } else { object[key] = value }
        }
        return .object(object)
    }
}
