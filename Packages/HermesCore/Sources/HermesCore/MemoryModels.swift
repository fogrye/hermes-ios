import Foundation

// Agent memory as Hermes Agent 0.22.7 serves it. Built-in memory is two files per agent, `MEMORY.md` (the agent's own
// notes) and `USER.md` (what it knows about the user); each is a list of entries joined by `\n§\n` and has a character
// budget. The entries come from `GET /api/learning/graph` (the "memory graph" Desktop draws), the full text of one from
// `GET /api/learning/node`, and edits go through `PUT`/`DELETE /api/learning/node`; a node id carries a digest of the
// entry's text, so an edit or delete of an entry that changed meanwhile is refused as stale. An optional external
// provider (`/api/memory`, `/api/memory/providers/{name}/config`) adds its own recall on top of the built-in files.

// MARK: - Files and entries

/// One of the two built-in memory files of an agent.
public enum MemoryFile: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// `MEMORY.md`: what the agent has learned about its work and environment.
    case memory
    /// `USER.md`: what the agent knows about the user.
    case user

    public var id: String { rawValue }

    public var fileName: String { self == .memory ? "MEMORY.md" : "USER.md" }

    /// The `source` the learning graph (and a node id) names the file by.
    var graphSource: String { self == .memory ? "memory" : "profile" }

    init?(graphSource: String) {
        switch graphSource {
        case "memory": self = .memory
        case "profile": self = .user
        default: return nil
        }
    }

    /// The `target` of `POST /api/memory/reset`.
    var resetTarget: String { rawValue }

    /// The key of the character budget in the agent's `memory` config section.
    var limitKey: String { self == .memory ? "memory_char_limit" : "user_char_limit" }

    /// The default budgets of the memory store (`MemoryStore.__init__`), used until the config says otherwise.
    public var defaultCharacterLimit: Int { self == .memory ? 2200 : 1375 }
}

/// One entry of a memory file.
public struct MemoryEntry: Identifiable, Hashable, Sendable {
    /// The learning-graph node id: `memory:<source>:<index>:<fingerprint>`.
    public var id: String
    public var file: MemoryFile
    /// Digest of the entry's text on the server; it changes whenever the text does.
    public var fingerprint: String
    /// The entry's text. The graph truncates it at `MemoryEntry.graphBodyLimit` characters; `isTruncated` says when
    /// the full text has to be read with `memoryEntryText`.
    public var text: String

    /// The most characters of an entry the learning graph carries.
    public static let graphBodyLimit = 1200

    public init(id: String, file: MemoryFile, fingerprint: String, text: String) {
        self.id = id
        self.file = file
        self.fingerprint = fingerprint
        self.text = text
    }

    public var isTruncated: Bool { text.count >= Self.graphBodyLimit }

    /// First non-empty line without Markdown heading marks: the row title.
    public var title: String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.drop { $0 == "#" || $0 == " " } }
            .first { !$0.isEmpty }
        return line.map(String.init) ?? text
    }

    /// Everything after the title line, flattened: the row's detail line.
    public var detail: String? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count > 1 else { return nil }
        return lines.dropFirst().joined(separator: " ")
    }
}

/// How much of a file's character budget is used. The store counts the entries joined by its delimiter.
public struct MemoryUsage: Hashable, Sendable {
    public var used: Int
    public var limit: Int

    public init(used: Int, limit: Int) {
        self.used = used
        self.limit = limit
    }

    public init(texts: [String], limit: Int) {
        self.init(used: MemoryText.characterCount(of: texts), limit: limit)
    }

    public var fraction: Double { limit > 0 ? min(1, Double(used) / Double(limit)) : 0 }
    public var isFull: Bool { limit > 0 && used >= limit }
    /// 85 % and above: the agent will soon have to consolidate before it can save anything new.
    public var isNearlyFull: Bool { limit > 0 && Double(used) / Double(limit) >= 0.85 }
}

/// The memory store's text rules.
public enum MemoryText {
    /// Entries are joined by this; a line holding only `§` is therefore the end of an entry.
    public static let delimiter = "\n§\n"

    /// The store counts the characters of the joined entries (`len(ENTRY_DELIMITER.join(entries))`).
    public static func characterCount(of entries: [String]) -> Int {
        entries.joined(separator: delimiter).count
    }

    /// What the store keeps of an edit: it trims the text.
    public static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `text` holds a line of only `§`, which the store would read as the start of another entry.
    public static func containsDelimiterLine(_ text: String) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: false).contains { $0.trimmingCharacters(in: .whitespaces) == "§" }
    }
}

// MARK: - Learning graph

/// `GET /api/learning/graph`, reduced to the memory entries. The graph also carries learned skills and their links
/// (`nodes`, `edges`), which are ignored here.
public struct MemoryGraph: Decodable, Sendable {
    public var entries: [MemoryEntry]

    private struct Node: Decodable {
        var id: String
        var kind: String?
    }

    private struct Card: Decodable {
        var source: String
        var fingerprint: String?
        var body: String?
        var title: String?
    }

    private enum CodingKeys: String, CodingKey { case nodes, memory }

    public init(entries: [MemoryEntry]) { self.entries = entries }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let nodes = try container.decodeIfPresent([Node].self, forKey: .nodes) ?? []
        let cards = try container.decodeIfPresent([Card].self, forKey: .memory) ?? []
        // The graph lists a card and its node in the same order; the digest in the id is the check that they pair up.
        let memoryNodes = nodes.filter { $0.kind == "memory" || $0.id.hasPrefix("memory:") }
        var unused = Array(cards.enumerated())
        var entries: [MemoryEntry] = []
        for (position, node) in memoryNodes.enumerated() {
            let parts = node.id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, let file = MemoryFile(graphSource: parts[1]) else { continue }
            let fingerprint = parts.count > 3 ? parts[3] : ""
            let match = unused.firstIndex { _, card in !fingerprint.isEmpty && card.fingerprint == fingerprint }
                ?? unused.firstIndex { index, card in index == position && card.source == parts[1] }
            guard let match else { continue }
            let card = unused.remove(at: match).element
            entries.append(MemoryEntry(
                id: node.id, file: file, fingerprint: fingerprint, text: card.body ?? card.title ?? ""
            ))
        }
        self.entries = entries
    }
}

// MARK: - Settings

/// The memory switches and budgets in an agent's config (`GET /api/config`, section `memory`).
public struct MemorySettings: Hashable, Sendable, Decodable {
    /// `MEMORY.md` is loaded into chats.
    public var memoryEnabled: Bool
    /// `USER.md` is loaded into chats.
    public var userProfileEnabled: Bool
    /// New memory writes wait for the user's approval (`/memory pending` in a chat).
    public var writeApproval: Bool
    public var memoryCharacterLimit: Int
    public var userCharacterLimit: Int
    /// The configured external provider (`""` = none).
    public var provider: String

    public init(
        memoryEnabled: Bool = true,
        userProfileEnabled: Bool = true,
        writeApproval: Bool = false,
        memoryCharacterLimit: Int = MemoryFile.memory.defaultCharacterLimit,
        userCharacterLimit: Int = MemoryFile.user.defaultCharacterLimit,
        provider: String = ""
    ) {
        self.memoryEnabled = memoryEnabled
        self.userProfileEnabled = userProfileEnabled
        self.writeApproval = writeApproval
        self.memoryCharacterLimit = memoryCharacterLimit
        self.userCharacterLimit = userCharacterLimit
        self.provider = provider
    }

    private struct Section: Decodable {
        var memoryEnabled: Bool?
        var userProfileEnabled: Bool?
        var writeApproval: Bool?
        var memoryCharLimit: Int?
        var userCharLimit: Int?
        var provider: String?

        enum CodingKeys: String, CodingKey {
            case memoryEnabled = "memory_enabled"
            case userProfileEnabled = "user_profile_enabled"
            case writeApproval = "write_approval"
            case memoryCharLimit = "memory_char_limit"
            case userCharLimit = "user_char_limit"
            case provider
        }
    }

    private enum CodingKeys: String, CodingKey { case memory }

    /// A config without a `memory` section means the defaults.
    public init(from decoder: any Decoder) throws {
        let section = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Section.self, forKey: .memory)
        self.init(
            memoryEnabled: section?.memoryEnabled ?? true,
            userProfileEnabled: section?.userProfileEnabled ?? true,
            writeApproval: section?.writeApproval ?? false,
            memoryCharacterLimit: section?.memoryCharLimit ?? MemoryFile.memory.defaultCharacterLimit,
            userCharacterLimit: section?.userCharLimit ?? MemoryFile.user.defaultCharacterLimit,
            provider: section?.provider ?? ""
        )
    }

    public func limit(of file: MemoryFile) -> Int { file == .memory ? memoryCharacterLimit : userCharacterLimit }

    public func isEnabled(_ file: MemoryFile) -> Bool { file == .memory ? memoryEnabled : userProfileEnabled }

    /// The `PUT /api/config` body that switches one file on or off (the server deep-merges it).
    public static func configBody(file: MemoryFile, enabled: Bool) -> [String: JSONValue] {
        let key = file == .memory ? "memory_enabled" : "user_profile_enabled"
        return ["config": .object(["memory": .object([key: .bool(enabled)])])]
    }
}

// MARK: - External providers

/// One memory provider plugin as `GET /api/memory` lists it.
public struct MemoryProviderStatus: Identifiable, Hashable, Sendable, Decodable {
    public enum Readiness: String, Sendable {
        /// Set up and loadable: it can be selected.
        case ready
        /// Needs a value (an API key, an endpoint) before it can load.
        case needsConfig = "needs_config"
        /// Its dependencies are missing or the plugin is switched off.
        case unavailable
        /// The agent names it but it is not installed.
        case missing
        case unknown
    }

    public var name: String
    public var description: String
    public var readiness: Readiness
    /// Environment variables the provider needs (`setup.required_env`).
    public var requiredEnvironment: [String]
    /// Programs it needs on the host (`setup.external_dependencies[].name`).
    public var externalDependencies: [String]

    public var id: String { name }

    public init(
        name: String,
        description: String = "",
        readiness: Readiness = .ready,
        requiredEnvironment: [String] = [],
        externalDependencies: [String] = []
    ) {
        self.name = name
        self.description = description
        self.readiness = readiness
        self.requiredEnvironment = requiredEnvironment
        self.externalDependencies = externalDependencies
    }

    private struct Setup: Decodable {
        struct Dependency: Decodable { var name: String? }
        var requiredEnv: [String]?
        var externalDependencies: [Dependency]?

        enum CodingKeys: String, CodingKey {
            case requiredEnv = "required_env"
            case externalDependencies = "external_dependencies"
        }
    }

    private enum CodingKeys: String, CodingKey { case name, description, status, setup }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        readiness = Readiness(rawValue: try c.decodeIfPresent(String.self, forKey: .status) ?? "") ?? .unknown
        let setup = try? c.decodeIfPresent(Setup.self, forKey: .setup)
        requiredEnvironment = setup?.requiredEnv ?? []
        externalDependencies = setup?.externalDependencies?.compactMap(\.name) ?? []
    }
}

/// `GET /api/memory`: the active external provider, the providers the host offers and the sizes of the built-in files.
public struct MemoryStatus: Hashable, Sendable, Decodable {
    /// The selected external provider; `""`: built-in memory only.
    public var active: String
    public var providers: [MemoryProviderStatus]
    /// Bytes on disk per built-in file (0: no file).
    public var fileSizes: [MemoryFile: Int]

    public init(active: String = "", providers: [MemoryProviderStatus] = [], fileSizes: [MemoryFile: Int] = [:]) {
        self.active = active
        self.providers = providers
        self.fileSizes = fileSizes
    }

    private enum CodingKeys: String, CodingKey {
        case active, providers
        case files = "builtin_files"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = try c.decodeIfPresent(String.self, forKey: .active) ?? ""
        providers = try c.decodeIfPresent([MemoryProviderStatus].self, forKey: .providers) ?? []
        let files = try c.decodeIfPresent([String: Int].self, forKey: .files) ?? [:]
        fileSizes = Dictionary(uniqueKeysWithValues: MemoryFile.allCases.map { ($0, files[$0.rawValue] ?? 0) })
    }

    public var activeProvider: MemoryProviderStatus? { providers.first { $0.name == active } }
}

/// One setting of a provider (`GET /api/memory/providers/{name}/config`).
public struct MemoryProviderField: Identifiable, Hashable, Sendable, Decodable {
    public enum Kind: String, Sendable {
        case text, secret, select, boolean, integer, number
    }

    public struct Option: Hashable, Sendable, Decodable {
        public var value: String
        public var label: String

        public init(value: String, label: String) {
            self.value = value
            self.label = label
        }
    }

    public var key: String
    public var label: String
    public var kind: Kind
    public var description: String
    public var placeholder: String
    public var isRequired: Bool
    /// The stored value as text (`""` for a secret: the server never sends those back).
    public var value: String
    /// A secret that is already stored.
    public var isSet: Bool
    public var options: [Option]
    /// Another field's value this one depends on (`{"mode": "cloud"}`): hidden while it differs.
    public var condition: [String: String]
    public var minimum: Double?
    public var maximum: Double?

    public var id: String { key }

    public init(
        key: String,
        label: String,
        kind: Kind = .text,
        description: String = "",
        placeholder: String = "",
        isRequired: Bool = false,
        value: String = "",
        isSet: Bool = false,
        options: [Option] = [],
        condition: [String: String] = [:],
        minimum: Double? = nil,
        maximum: Double? = nil
    ) {
        self.key = key
        self.label = label
        self.kind = kind
        self.description = description
        self.placeholder = placeholder
        self.isRequired = isRequired
        self.value = value
        self.isSet = isSet
        self.options = options
        self.condition = condition
        self.minimum = minimum
        self.maximum = maximum
    }

    private enum CodingKeys: String, CodingKey {
        case key, label, kind, description, placeholder, required, value
        case isSet = "is_set"
        case options, when, minimum, maximum
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? key
        kind = Kind(rawValue: try c.decodeIfPresent(String.self, forKey: .kind) ?? "") ?? .text
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder) ?? ""
        isRequired = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        value = Self.text(from: try c.decodeIfPresent(JSONValue.self, forKey: .value))
        isSet = try c.decodeIfPresent(Bool.self, forKey: .isSet) ?? false
        options = try c.decodeIfPresent([Option].self, forKey: .options) ?? []
        let when = try c.decodeIfPresent([String: JSONValue].self, forKey: .when) ?? [:]
        condition = when.mapValues { Self.text(from: $0) }
        minimum = try c.decodeIfPresent(Double.self, forKey: .minimum)
        maximum = try c.decodeIfPresent(Double.self, forKey: .maximum)
    }

    /// A stored value as the text a form edits (booleans as `true`/`false`, whole numbers without a fraction).
    static func text(from value: JSONValue?) -> String {
        switch value {
        case let .string(text): text
        case let .bool(flag): flag ? "true" : "false"
        case let .number(number): number == number.rounded() && abs(number) < 1e15 ? "\(Int(number))" : "\(number)"
        default: ""
        }
    }
}

/// A provider's settings form.
public struct MemoryProviderConfig: Hashable, Sendable, Decodable {
    public var name: String
    public var label: String
    public var fields: [MemoryProviderField]

    public init(name: String, label: String, fields: [MemoryProviderField]) {
        self.name = name
        self.label = label
        self.fields = fields
    }

    private enum CodingKeys: String, CodingKey { case name, label, fields }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? name
        fields = try c.decodeIfPresent([MemoryProviderField].self, forKey: .fields) ?? []
    }

    /// The fields to show for `values` (what the form holds now): a field with a `when` condition appears while every
    /// field it names holds the expected value.
    public func visibleFields(values: [String: String]) -> [MemoryProviderField] {
        fields.filter { field in
            field.condition.allSatisfy { key, expected in
                let current = values[key] ?? fields.first { $0.key == key }?.value ?? ""
                return current == expected
            }
        }
    }
}

// MARK: - Errors and reset

/// Why a memory call failed in a way the screen words specially.
public enum MemoryError: Error, Equatable, Sendable {
    /// The entry was changed or removed since it was listed (its node id no longer names it).
    case entryChanged
    /// The server refused the edit (over budget, empty).
    case rejected(String)
}

/// What `POST /api/memory/reset` deletes.
public enum MemoryResetTarget: String, Sendable {
    case all, memory, user
}

// MARK: - Service

/// Agent memory over the dashboard REST API. Every call names the agent (`profile`; `nil` = the default agent).
public protocol MemoryServicing: Sendable {
    /// `GET /api/learning/graph`: the entries of both built-in files, `MEMORY.md` first.
    func memoryEntries(profile: String?) async throws -> [MemoryEntry]
    /// `GET /api/learning/node`: the full text of one entry. Throws `MemoryError.entryChanged` when it is gone.
    func memoryEntryText(id: String, profile: String?) async throws -> String
    /// `PUT /api/learning/node`. Throws `MemoryError.entryChanged` when the entry changed since it was listed and
    /// `MemoryError.rejected` when the store refuses the text.
    func updateMemoryEntry(id: String, text: String, profile: String?) async throws
    /// `DELETE /api/learning/node`. Throws `MemoryError.entryChanged` when the entry changed since it was listed.
    func deleteMemoryEntry(id: String, profile: String?) async throws
    /// `GET /api/config`, reduced to the memory section.
    func memorySettings(profile: String?) async throws -> MemorySettings
    /// `PUT /api/config`: switches `MEMORY.md` or `USER.md` in or out of chats.
    func setMemoryFile(_ file: MemoryFile, enabled: Bool, profile: String?) async throws
    /// `GET /api/memory`.
    func memoryStatus(profile: String?) async throws -> MemoryStatus
    /// `PUT /api/memory/provider`; `""` selects built-in memory only. The server refuses a provider that is not ready.
    func selectMemoryProvider(_ name: String, profile: String?) async throws
    /// `GET /api/memory/providers/{name}/config`.
    func memoryProviderConfig(name: String, profile: String?) async throws -> MemoryProviderConfig
    /// `PUT /api/memory/providers/{name}/config`: stores the values and, when the provider then is ready, selects it.
    func saveMemoryProviderConfig(name: String, values: [String: JSONValue], profile: String?) async throws
    /// `POST /api/memory/reset`: deletes the file(s); returns the names of the files that existed.
    func resetMemory(_ target: MemoryResetTarget, profile: String?) async throws -> [String]
}
