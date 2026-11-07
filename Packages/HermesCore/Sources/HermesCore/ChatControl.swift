import Foundation

// Chat control: busy-turn input, rewind, compression, branching, context usage, slash commands and `@` completion.
// Every shape here was captured from a live Hermes 0.22.7 dashboard (see the fixtures of HermesChatTests).

// MARK: - Busy-turn input

/// What a message sent while a turn runs does (`config.get busy`, the server's `display.busy_input_mode`).
public enum BusyInputMode: String, Hashable, Sendable, CaseIterable {
    /// Stop the reply and redirect the turn with the new message.
    case interrupt
    /// Inject the message into the next tool result without stopping.
    case steer
    /// Keep it for the next turn.
    case queue

    /// Unknown words fall back to the server default.
    public init(serverValue: String?) {
        self = serverValue.flatMap { Self(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) } ?? .interrupt
    }
}

/// `session.steer` / `session.redirect` answer.
public enum CorrectionStatus: String, Hashable, Sendable {
    /// Accepted for the running turn (a steer waits for the next tool boundary).
    case queued
    /// The running turn was redirected.
    case redirected
    /// No turn is running (or none accepts it): nothing was delivered.
    case rejected
}

// MARK: - Rewind, compression, branching

/// What `prompt.submit` drops before it sends: the user turn `rowID` and everything after it.
public struct Truncation: Hashable, Sendable {
    public var rowID: Int
    /// The cut archives later user turns and the user confirmed it (`confirm_deep_truncate`).
    public var confirmedDeep: Bool

    public init(rowID: Int, confirmedDeep: Bool = false) {
        self.rowID = rowID
        self.confirmedDeep = confirmedDeep
    }
}

/// `session.compress` answer.
public struct CompressionResult: Hashable, Sendable {
    public var noop: Bool
    public var aborted: Bool
    public var refusedWouldGrow: Bool
    public var headline: String
    public var tokenLine: String
    public var note: String?
    public var removedMessages: Int
    public var beforeMessages: Int?
    public var afterMessages: Int?
    public var beforeTokens: Int?
    public var afterTokens: Int?
    /// Another compression holds the lock: nothing ran.
    public var lockHeld: Bool

    public init(
        noop: Bool = false,
        aborted: Bool = false,
        refusedWouldGrow: Bool = false,
        headline: String = "",
        tokenLine: String = "",
        note: String? = nil,
        removedMessages: Int = 0,
        beforeMessages: Int? = nil,
        afterMessages: Int? = nil,
        beforeTokens: Int? = nil,
        afterTokens: Int? = nil,
        lockHeld: Bool = false
    ) {
        self.noop = noop
        self.aborted = aborted
        self.refusedWouldGrow = refusedWouldGrow
        self.headline = headline
        self.tokenLine = tokenLine
        self.note = note
        self.removedMessages = removedMessages
        self.beforeMessages = beforeMessages
        self.afterMessages = afterMessages
        self.beforeTokens = beforeTokens
        self.afterTokens = afterTokens
        self.lockHeld = lockHeld
    }

    /// The server's own sentence ("No changes from compression: 6 messages"), with its token line.
    public var summary: String {
        [headline, tokenLine, note ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The transcript changed (something was folded into a summary).
    public var changedTranscript: Bool { !noop && !aborted && !refusedWouldGrow && !lockHeld }

    public init(json: JSONValue) {
        let summary = json["summary"]
        self.init(
            noop: summary?["noop"]?.boolValue ?? false,
            aborted: summary?["aborted"]?.boolValue ?? false,
            refusedWouldGrow: summary?["refused_would_grow"]?.boolValue ?? false,
            headline: summary?["headline"]?.stringValue ?? json["message"]?.stringValue ?? "",
            tokenLine: summary?["token_line"]?.stringValue ?? "",
            note: summary?["note"]?.stringValue,
            removedMessages: json["removed"]?.intValue ?? 0,
            beforeMessages: json["before_messages"]?.intValue,
            afterMessages: json["after_messages"]?.intValue,
            beforeTokens: json["before_tokens"]?.intValue,
            afterTokens: json["after_tokens"]?.intValue,
            lockHeld: json["lock_held"]?.boolValue ?? (json["compressed"]?.boolValue == false)
        )
    }
}

/// `session.branch` / `session.branch_whole` answer: the new chat.
public struct BranchedSession: Hashable, Sendable {
    public var runtimeID: String
    public var storedID: String
    public var title: String
    public var parentID: String?
    public var messageCount: Int

    public init(runtimeID: String, storedID: String, title: String, parentID: String?, messageCount: Int) {
        self.runtimeID = runtimeID
        self.storedID = storedID
        self.title = title
        self.parentID = parentID
        self.messageCount = messageCount
    }
}

// MARK: - Context usage

/// Token counters of a session (`session.usage`, `usage` of `session.info` / `session.usage` events and `message.complete`).
public struct SessionUsage: Hashable, Sendable {
    public var model: String?
    public var inputTokens: Int
    public var outputTokens: Int
    public var totalTokens: Int
    public var calls: Int
    public var compressions: Int?
    /// The context window: absent until the provider (or the local estimate) reports it.
    public var contextUsed: Int?
    public var contextMax: Int?
    public var contextPercent: Int?
    public var contextEstimated: Bool

    public init(
        model: String? = nil,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        totalTokens: Int = 0,
        calls: Int = 0,
        compressions: Int? = nil,
        contextUsed: Int? = nil,
        contextMax: Int? = nil,
        contextPercent: Int? = nil,
        contextEstimated: Bool = false
    ) {
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens
        self.calls = calls
        self.compressions = compressions
        self.contextUsed = contextUsed
        self.contextMax = contextMax
        self.contextPercent = contextPercent
        self.contextEstimated = contextEstimated
    }

    public init(json: JSONValue) {
        self.init(
            model: json["model"]?.stringValue,
            inputTokens: json["input"]?.intValue ?? 0,
            outputTokens: json["output"]?.intValue ?? 0,
            totalTokens: json["total"]?.intValue ?? 0,
            calls: json["calls"]?.intValue ?? 0,
            compressions: json["compressions"]?.intValue,
            contextUsed: json["context_used"]?.intValue,
            contextMax: json["context_max"]?.intValue,
            contextPercent: json["context_percent"]?.intValue,
            contextEstimated: json["context_estimated"]?.boolValue ?? false
        )
    }

    /// The context window reading, `nil` while the window size is unknown.
    public var meter: ContextMeter? {
        guard let contextMax, contextMax > 0 else { return nil }
        return ContextMeter(used: contextUsed ?? 0, max: contextMax, percent: contextPercent, isEstimate: contextEstimated)
    }
}

/// One slice of the context window ("Conversation", "System prompt", …).
public struct ContextCategory: Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var tokens: Int

    public init(id: String, label: String, tokens: Int) {
        self.id = id
        self.label = label
        self.tokens = tokens
    }
}

/// `session.context_breakdown` answer.
public struct ContextBreakdown: Hashable, Sendable {
    public var categories: [ContextCategory]
    public var contextUsed: Int
    public var contextMax: Int
    public var contextPercent: Int
    public var isEstimate: Bool
    public var model: String?

    public init(
        categories: [ContextCategory], contextUsed: Int, contextMax: Int, contextPercent: Int, isEstimate: Bool, model: String? = nil
    ) {
        self.categories = categories
        self.contextUsed = contextUsed
        self.contextMax = contextMax
        self.contextPercent = contextPercent
        self.isEstimate = isEstimate
        self.model = model
    }

    public init(json: JSONValue) {
        let categories = (json["categories"]?.arrayValue ?? []).compactMap { entry -> ContextCategory? in
            guard let id = entry["id"]?.stringValue else { return nil }
            return ContextCategory(id: id, label: entry["label"]?.stringValue ?? id, tokens: entry["tokens"]?.intValue ?? 0)
        }
        self.init(
            categories: categories,
            contextUsed: json["context_used"]?.intValue ?? 0,
            contextMax: json["context_max"]?.intValue ?? 0,
            contextPercent: json["context_percent"]?.intValue ?? 0,
            isEstimate: json["context_estimated"]?.boolValue ?? false,
            model: json["model"]?.stringValue
        )
    }

    /// A breakdown of an agent that is not built yet is all zeros: nothing to show.
    public var meter: ContextMeter? {
        contextMax > 0 ? ContextMeter(used: contextUsed, max: contextMax, percent: contextPercent, isEstimate: isEstimate) : nil
    }
}

/// How full the context window is. Pure math for the gauge and its labels.
public struct ContextMeter: Hashable, Sendable {
    public enum Level: Hashable, Sendable {
        case normal, high, critical
    }

    public var used: Int
    public var max: Int
    /// The server's rounded percentage, when it gave one.
    public var reportedPercent: Int?
    public var isEstimate: Bool

    public init(used: Int, max: Int, percent: Int? = nil, isEstimate: Bool = false) {
        self.used = Swift.max(0, used)
        self.max = Swift.max(0, max)
        reportedPercent = percent
        self.isEstimate = isEstimate
    }

    /// 0…1.
    public var fraction: Double {
        guard max > 0 else { return 0 }
        return Swift.min(1, Double(used) / Double(max))
    }

    /// 0…100, the server's number when it sent one.
    public var percent: Int {
        if let reportedPercent { return Swift.max(0, Swift.min(100, reportedPercent)) }
        return Int((fraction * 100).rounded())
    }

    public var level: Level {
        switch percent {
        case 90...: .critical
        case 70...: .high
        default: .normal
        }
    }

    /// "~13K / 256K" ("~" marks a local estimate).
    public var tokensLabel: String {
        "\(isEstimate ? "~" : "")\(Self.compact(used)) / \(Self.compact(max))"
    }

    /// "5% full".
    public var percentLabel: String { "\(percent)% full" }

    /// 950 → "950", 13059 → "13K", 9500 → "9.5K", 256000 → "256K", 1_250_000 → "1.3M".
    public static func compact(_ value: Int) -> String {
        let value = Swift.max(0, value)
        switch value {
        case ..<1000:
            return "\(value)"
        case ..<10_000:
            return trimmed(Double(value) / 1000) + "K"
        case ..<1_000_000:
            return "\(Int((Double(value) / 1000).rounded()))K"
        default:
            return trimmed(Double(value) / 1_000_000) + "M"
        }
    }

    private static func trimmed(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
    }
}

// MARK: - Slash commands and `@` references

/// One row of the suggestion list above the composer.
public struct SlashSuggestion: Hashable, Sendable, Identifiable {
    public enum Kind: String, Hashable, Sendable {
        case command, skill
        /// An argument of a command (`/reasoning high`).
        case option
    }

    /// What the server inserts: the command word without its slash (`retry`), or an argument (`high`).
    public var text: String
    /// What to show (`/retry`, `high`).
    public var display: String
    public var meta: String
    public var kind: Kind

    public var id: String { "\(kind.rawValue):\(display)" }

    public init(text: String, display: String, meta: String = "", kind: Kind) {
        self.text = text
        self.display = display
        self.meta = meta
        self.kind = kind
    }
}

/// `complete.slash` answer: `replaceFrom` is the column (in the typed text) the accepted item replaces from.
public struct SlashCompletions: Hashable, Sendable {
    public var items: [SlashSuggestion]
    public var replaceFrom: Int

    public init(items: [SlashSuggestion], replaceFrom: Int) {
        self.items = items
        self.replaceFrom = replaceFrom
    }

    public init(json: JSONValue) {
        let replaceFrom = json["replace_from"]?.intValue ?? 1
        let items = (json["items"]?.arrayValue ?? []).compactMap { entry -> SlashSuggestion? in
            guard let text = entry["text"]?.stringValue else { return nil }
            let display = entry["display"]?.stringValue ?? text
            let kind: SlashSuggestion.Kind = replaceFrom > 1 ? .option : (entry["kind"]?.stringValue == "skill" ? .skill : .command)
            return SlashSuggestion(text: text, display: display, meta: entry["meta"]?.stringValue ?? "", kind: kind)
        }
        self.init(items: items, replaceFrom: replaceFrom)
    }
}

/// How a command takes its argument (`argument_mode` of the catalog).
public enum SlashArgumentMode: String, Hashable, Sendable {
    case options, text, mixed
}

/// `commands.catalog`: every slash command and skill the server offers.
public struct CommandCatalog: Hashable, Sendable {
    public struct Entry: Hashable, Sendable, Identifiable {
        /// With its slash (`/retry`).
        public var command: String
        public var description: String
        public var category: String?
        public var kind: SlashSuggestion.Kind
        public var argumentMode: SlashArgumentMode?
        /// Why the desktop hides it (`terminal`, `messaging`, `settings`, `advanced`, `hidden`, `composer-voice`).
        public var desktopDisposition: String?
        /// The skill's activity count (for ranking).
        public var usage: Int
        public var origin: String?
        public var isAlias: Bool

        public init(
            command: String,
            description: String = "",
            category: String? = nil,
            kind: SlashSuggestion.Kind = .command,
            argumentMode: SlashArgumentMode? = nil,
            desktopDisposition: String? = nil,
            usage: Int = 0,
            origin: String? = nil,
            isAlias: Bool = false
        ) {
            self.command = command
            self.description = description
            self.category = category
            self.kind = kind
            self.argumentMode = argumentMode
            self.desktopDisposition = desktopDisposition
            self.usage = usage
            self.origin = origin
            self.isAlias = isAlias
        }

        public var id: String { command }
        /// The command word without its slash.
        public var name: String { String(command.dropFirst()) }
    }

    public var entries: [Entry]
    /// Lower-cased alias → canonical command, both with their slash (`/reset` → `/new`): what `canon` of the catalog says.
    public var canon: [String: String]

    public init(entries: [Entry] = [], canon: [String: String] = [:]) {
        self.entries = entries
        self.canon = canon
    }

    /// The entry `command` (with its slash, any case) names: the command itself or the command it is an alias of.
    /// `nil` when the server has no such command.
    public func entry(forCommand command: String) -> Entry? {
        let key = command.lowercased()
        if let entry = entries.first(where: { $0.command.lowercased() == key }) { return entry }
        guard let target = canon[key], target != key else { return nil }
        return entries.first { $0.command.lowercased() == target }
    }

    public init(json: JSONValue) {
        var canon: [String: String] = [:]
        for (alias, target) in json["canon"]?.objectValue ?? [:] {
            if let target = target.stringValue { canon[alias.lowercased()] = target.lowercased() }
        }
        let meta = json["commands"]?.objectValue ?? [:]
        let skills = json["skills"]?.objectValue ?? [:]
        var seen = Set<String>()
        var entries: [Entry] = []

        func add(command: String, description: String, category: String?) {
            let key = command.lowercased()
            guard seen.insert(key).inserted else { return }
            let skill = skills[key]
            let info = meta[key]
            let canonical = canon[key] ?? key
            entries.append(Entry(
                command: command, description: description, category: category,
                kind: skill != nil || (info == nil && category == nil) ? .skill : .command,
                argumentMode: info?["argument_mode"]?.stringValue.flatMap(SlashArgumentMode.init(rawValue:)),
                desktopDisposition: info?["desktop"]?.stringValue,
                usage: skill?["usage"]?.intValue ?? 0, origin: skill?["origin"]?.stringValue,
                isAlias: canonical != key
            ))
        }

        for category in json["categories"]?.arrayValue ?? [] {
            let name = category["name"]?.stringValue
            for pair in category["pairs"]?.arrayValue ?? [] {
                guard let items = pair.arrayValue, let command = items.first?.stringValue else { continue }
                add(command: command, description: items.dropFirst().first?.stringValue ?? "", category: name)
            }
        }
        // Skills and quick commands come only with the flat list.
        for pair in json["pairs"]?.arrayValue ?? [] {
            guard let items = pair.arrayValue, let command = items.first?.stringValue else { continue }
            add(command: command, description: items.dropFirst().first?.stringValue ?? "", category: nil)
        }
        self.init(entries: entries, canon: canon)
    }
}

/// One `@` reference suggestion (`complete.path`).
public struct PathSuggestion: Hashable, Sendable, Identifiable {
    /// What replaces the typed token (`@file:hermes-ios/README.md`, `@folder:Sources/`).
    public var text: String
    public var display: String
    /// "dir", a parent path, or a hint ("git diff").
    public var meta: String

    public var id: String { text }

    public init(text: String, display: String, meta: String = "") {
        self.text = text
        self.display = display
        self.meta = meta
    }

    /// A folder: choosing it descends instead of finishing the reference.
    public var isFolder: Bool { text.hasSuffix("/") }
    /// A prefix the user keeps typing after (`@file:`, `@url:`).
    public var isIncomplete: Bool { text.hasSuffix(":") }

    public init?(json: JSONValue) {
        guard let text = json["text"]?.stringValue else { return nil }
        self.init(text: text, display: json["display"]?.stringValue ?? text, meta: json["meta"]?.stringValue ?? "")
    }
}

/// What running a slash command on the server came back with (`slash.exec`, `command.dispatch`).
public enum SlashOutcome: Hashable, Sendable {
    /// Text to show (the command's output).
    case output(String)
    /// Send `message` as the next turn (`/retry`).
    case send(message: String, notice: String?)
    /// Put `message` into the composer (`/undo`).
    case prefill(message: String, notice: String?)
    /// A skill was invoked: send `message` (the expanded skill) but show `display`.
    case skill(message: String, display: String?, name: String?)
    /// The command is another command.
    case alias(target: String)

    /// Decodes `slash.exec` (`{output,warning}` or a directive) and `command.dispatch` (a directive).
    public init?(json: JSONValue) {
        if let type = json["type"]?.stringValue {
            switch type {
            case "exec", "plugin":
                self = .output(json["output"]?.stringValue ?? "")
            case "alias":
                guard let target = json["target"]?.stringValue else { return nil }
                self = .alias(target: target)
            case "send":
                self = .send(message: json["message"]?.stringValue ?? "", notice: json["notice"]?.stringValue)
            case "prefill":
                self = .prefill(message: json["message"]?.stringValue ?? "", notice: json["notice"]?.stringValue)
            case "skill":
                self = .skill(
                    message: json["message"]?.stringValue ?? "", display: json["display"]?.stringValue, name: json["name"]?.stringValue
                )
            default:
                return nil
            }
            return
        }
        guard let output = json["output"]?.stringValue else { return nil }
        let warning = json["warning"]?.stringValue ?? ""
        self = .output(warning.isEmpty ? output : output + "\n" + warning)
    }
}

// MARK: - Service

/// The chat actions beyond sending and stopping. Implemented by the gateway client; `GatewayServicing` includes it.
public protocol ChatControlServicing: Sendable {
    /// `config.get busy`: what a message sent mid-turn does in this session.
    func busyMode(runtimeID: String) async throws -> BusyInputMode
    /// `session.steer`: inject `text` into the next tool result.
    func steer(runtimeID: String, text: String) async throws -> CorrectionStatus
    /// `session.redirect`: stop the reply and continue the turn with `text`.
    func redirect(runtimeID: String, text: String) async throws -> CorrectionStatus
    /// `prompt.submit` with `truncate_before_row_id`: drops the user turn `truncation.rowID` and everything after it, then
    /// sends `text` (regenerate = the same text, edit = new text). The session must be idle.
    func submit(runtimeID: String, text: String, truncating truncation: Truncation) async throws -> SubmitReceipt
    /// `session.undo`: drops the last user turn and its reply. Returns how many messages went.
    func undo(runtimeID: String) async throws -> Int
    /// `session.compress` (idle sessions only). Slow: the request waits as long as the summary takes.
    func compress(runtimeID: String, focus: String?) async throws -> CompressionResult
    /// `session.branch` (`messageCount` = the first N messages) or `session.branch_whole`.
    func branch(runtimeID: String, messageCount: Int?) async throws -> BranchedSession
    /// `session.usage`.
    func usage(runtimeID: String) async throws -> SessionUsage
    /// `session.context_breakdown`.
    func contextBreakdown(runtimeID: String) async throws -> ContextBreakdown

    /// `commands.catalog`; `runtimeID == nil` asks for the profile's catalog (a chat without a session yet).
    func commandCatalog(runtimeID: String?, profile: String?) async throws -> CommandCatalog
    /// `complete.slash` for the typed text (starting with `/`).
    func completeSlash(text: String, runtimeID: String?, profile: String?) async throws -> SlashCompletions
    /// `complete.path` for an `@` token (including the `@`).
    func completePath(word: String, runtimeID: String?, profile: String?) async throws -> [PathSuggestion]
    /// `slash.exec`, falling back to `command.dispatch` (skills, quick commands) when the worker does not know the command.
    func runSlash(runtimeID: String, name: String, argument: String) async throws -> SlashOutcome
    /// `image.attach` with a path that is already on the host (re-sending a message that had a picture).
    func attachHostImage(runtimeID: String, path: String) async throws
}
