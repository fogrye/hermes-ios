import Foundation
import HermesCore
import Observation

// MARK: - Trigger

/// What the draft asks the suggestion list for: a slash command being typed at the start, or an `@` reference at the end.
nonisolated enum ComposerTrigger: Equatable {
    /// The whole draft is a command (`/re`, `/reasoning h`).
    case slash(text: String)
    /// The draft ends in an `@` token (`@fi`, `@file:hermes-ios/RE`).
    case mention(word: String)

    /// `/` at the start with a bare command name (`/usr/local` is prose, so is a command on a second line); the argument
    /// stage (`/reasoning h`) stays a slash trigger. Otherwise an `@` token that starts a word at the end of the draft.
    static func detect(in draft: String) -> Self? {
        if draft.first == "/", !draft.contains("\n") {
            let name = draft.prefix { !$0.isWhitespace }
            if !name.dropFirst().contains("/") { return .slash(text: draft) }
            return nil
        }
        guard let last = draft.last, !last.isWhitespace else { return nil }
        let token = draft.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        guard token.first == "@", token.count >= 1 else { return nil }
        // `@` must start the word (an e-mail address is not a reference).
        let start = draft.index(draft.endIndex, offsetBy: -token.count)
        if start > draft.startIndex, !draft[draft.index(before: start)].isWhitespace { return nil }
        return .mention(word: token)
    }
}

// MARK: - Suggestions

/// One row of the suggestion list.
nonisolated struct ComposerSuggestion: Identifiable, Hashable {
    enum Kind: Hashable {
        case command, skill, option, file, folder, reference, agent
    }

    var title: String
    var detail: String
    var kind: Kind
    /// What accepting it writes into the draft (see `ComposerSuggestionsModel.accepted`).
    var insertion: String
    /// The command takes an argument: accepting adds a space after it.
    var continuesWithSpace: Bool

    var id: String { "\(kind):\(insertion)" }

    /// Section header of the list.
    var group: String {
        switch kind {
        case .command: "Commands"
        case .skill: "Skills"
        case .option: "Options"
        case .agent: "Agents"
        case .file, .folder: "Files"
        case .reference: "References"
        }
    }

    /// "[N]" of "(usage: /undo [N])": what the command takes, for a hint next to its name.
    var usageHint: String? {
        guard let range = detail.range(of: "(usage: ", options: .backwards), detail.hasSuffix(")") else { return nil }
        let usage = detail[range.upperBound...].dropLast()
        let words = usage.split(separator: " ", maxSplits: 1)
        guard words.count == 2 else { return nil }
        return String(words[1])
    }

    /// The description without its trailing "(usage: …)".
    var summary: String {
        guard let range = detail.range(of: " (usage: ", options: .backwards), detail.hasSuffix(")") else { return detail }
        return String(detail[..<range.lowerBound])
    }
}

// MARK: - Ranking (pure)

/// Which catalog entries the phone offers and in what order. Ports Desktop's `isDesktopSlashSuggestion` /
/// `rankSkillCommands` and adds instant local filtering of the catalog.
nonisolated enum SlashRanking {
    /// Desktop dispositions that hide a command (terminal-only, messaging-only, settings-owned, …).
    static let hiddenDispositions: Set<String> = ["terminal", "messaging", "settings", "advanced", "hidden", "composer-voice"]
    /// Commands whose answer arrives as a separate event this app does not show.
    static let unsupported: Set<String> = ["/reload-mcp", "/reload_mcp", "/wake", "/pet", "/hatch"]

    static func isOffered(_ entry: CommandCatalog.Entry) -> Bool {
        if let disposition = entry.desktopDisposition, hiddenDispositions.contains(disposition) { return false }
        return !unsupported.contains(entry.command.lowercased())
    }

    /// `query` is what follows the slash (no whitespace). Empty browses: commands in catalog order, then skills by use
    /// (never-used bundled skills stay out of the browsing list; a search never hides a match).
    static func suggestions(query: String, in catalog: CommandCatalog, limit: Int = 40) -> [SlashSuggestion] {
        let needle = query.lowercased()
        var scored: [(entry: CommandCatalog.Entry, score: Int, order: Int)] = []
        for (order, entry) in catalog.entries.enumerated() where isOffered(entry) {
            if needle.isEmpty {
                if entry.isAlias { continue }
                if entry.kind == .skill, entry.origin == "bundled", entry.usage == 0 { continue }
                scored.append((entry, 0, order))
                continue
            }
            let score = match(needle, in: entry.name.lowercased())
            guard score > 0 else { continue }
            // An alias shows when typed exactly (the list would otherwise carry every duplicate).
            if entry.isAlias, score < 100 { continue }
            scored.append((entry, score, order))
        }
        scored.sort { lhs, rhs in
            if lhs.entry.kind != rhs.entry.kind { return lhs.entry.kind == .command }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.entry.kind == .skill, lhs.entry.usage != rhs.entry.usage { return lhs.entry.usage > rhs.entry.usage }
            if needle.isEmpty, lhs.entry.kind == .command { return lhs.order < rhs.order }
            return lhs.entry.name.localizedCompare(rhs.entry.name) == .orderedAscending
        }
        return scored.prefix(limit).map { item in
            SlashSuggestion(text: item.entry.name, display: item.entry.command, meta: item.entry.description, kind: item.entry.kind)
        }
    }

    /// 100 exact, 80 prefix, 60 a hyphen/underscore-separated word starts with it, 40 contains it, 20 subsequence, 0 none.
    static func match(_ needle: String, in name: String) -> Int {
        if name == needle { return 100 }
        if name.hasPrefix(needle) { return 80 }
        for separator in ["-", "_"] where name.contains(separator + needle) { return 60 }
        if name.contains(needle) { return 40 }
        var remaining = needle[...]
        for character in name where character == remaining.first {
            remaining = remaining.dropFirst()
            if remaining.isEmpty { return 20 }
        }
        return 0
    }

    /// Whether accepting the command should leave the caret after a space for its argument.
    static func takesArgument(_ command: String, in catalog: CommandCatalog?) -> Bool {
        guard let entry = catalog?.entries.first(where: { $0.command.lowercased() == command.lowercased() }) else { return false }
        return entry.kind == .skill || entry.argumentMode != nil
    }
}

// MARK: - Model

/// The suggestion list of one composer: reads the draft, asks the server (catalog once, completions for arguments and `@`
/// references, debounced), and turns an accepted suggestion into the new draft.
@MainActor
@Observable
final class ComposerSuggestionsModel {
    struct Scope: Equatable {
        var runtimeID: String?
        var profile: String?
        /// The folder a chat without a session yet will run in (a new chat in a project): `@` completes that folder's files.
        var cwd: String?

        var key: String { runtimeID.map { "rt:\($0)" } ?? "profile:\(profile ?? "")" }
    }

    private(set) var items: [ComposerSuggestion] = []
    private(set) var isLoading = false
    /// The draft the list was last dismissed for: it stays hidden until the draft changes.
    @ObservationIgnored private var dismissedFor: String?

    @ObservationIgnored private let service: any ChatControlServicing
    @ObservationIgnored private let scope: () -> Scope
    /// The agents an `@` can name (the Bots list); mentions of them are identified for the model, see `BotMentions`.
    @ObservationIgnored private let agents: @MainActor () -> [BotProfile]
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var catalog: CommandCatalog?
    @ObservationIgnored private var catalogKey: String?
    @ObservationIgnored private var catalogTask: Task<CommandCatalog?, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var trigger: ComposerTrigger?
    @ObservationIgnored private var lastSlash: (text: String, replaceFrom: Int)?

    init(
        service: any ChatControlServicing,
        scope: @escaping () -> Scope,
        agents: @escaping @MainActor () -> [BotProfile] = { [] },
        sleep: @escaping Sleep = Sleeper.real,
        debounce: Duration = .milliseconds(120)
    ) {
        self.service = service
        self.scope = scope
        self.agents = agents
        self.sleep = sleep
        self.debounce = debounce
    }

    var isVisible: Bool { !items.isEmpty }

    /// Bumped whenever a catalog arrives: a draft that opens with a command is highlighted once the catalog can say it is one.
    private(set) var catalogRevision = 0
    @ObservationIgnored private var mentionDirectory: (roster: [BotProfile], active: String?, directory: BotMentions.Directory)?
    @ObservationIgnored private var prefetchedKey: String?

    /// The catalog entry of `/command`, once the catalog has loaded.
    func entry(for command: String) -> CommandCatalog.Entry? {
        catalog?.entries.first { $0.command.lowercased() == command.lowercased() }
    }

    /// What the composer marks in `draft`: a leading `/command` the catalog offers (the autocomplete's visibility rules, aliases
    /// included), `@agent` mentions of the roster, and `@file:`-style references. Cheap on a keystroke: a draft without a
    /// leading `/` and without `@` costs two checks, the roster's name table is built once per roster.
    func highlights(in draft: String) -> [ComposerHighlight] {
        var found: [ComposerHighlight] = []
        if let span = ComposerHighlights.commandSpan(in: draft), let catalog, catalogKey == scope().key,
           let entry = catalog.entry(forCommand: String(draft[span])), SlashRanking.isOffered(entry) {
            found.append(ComposerHighlight(kind: entry.kind == .skill ? .skill : .command, range: span))
        }
        guard draft.utf8.contains(UInt8(ascii: "@")) else { return found }
        found += ComposerHighlights.referenceSpans(in: draft).map { ComposerHighlight(kind: .reference, range: $0) }
        let directory = directory()
        if !directory.isEmpty {
            found += BotMentions.mentions(in: draft, directory: directory).map { ComposerHighlight(kind: .agent, range: $0.range) }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func directory() -> BotMentions.Directory {
        let roster = agents()
        let active = scope().profile
        if let cached = mentionDirectory, cached.roster == roster, cached.active == active { return cached.directory }
        let directory = BotMentions.Directory(roster: roster, active: active)
        mentionDirectory = (roster, active, directory)
        return directory
    }

    /// The composer's draft changed (typed, restored or prefilled).
    func draftChanged(_ draft: String) {
        if draft == dismissedFor { return }
        dismissedFor = nil
        prefetchCatalogForHighlight(draft)
        guard let trigger = ComposerTrigger.detect(in: draft) else {
            clear()
            return
        }
        self.trigger = trigger
        generation += 1
        let mine = generation
        task?.cancel()
        switch trigger {
        case let .slash(text):
            updateSlash(text: text, generation: mine)
        case let .mention(word):
            // Agents are known locally: they show at once, the server's references follow.
            let local = agentSuggestions(for: word)
            if !local.isEmpty { publish(local) }
            task = Task { [weak self] in await self?.loadMention(word: word, generation: mine) }
        }
    }

    /// Hides the list until the draft changes.
    func dismiss(draft: String) {
        dismissedFor = draft
        clear()
    }

    private func clear() {
        generation += 1
        task?.cancel()
        trigger = nil
        lastSlash = nil
        isLoading = false
        if !items.isEmpty { items = [] }
    }

    // MARK: Slash

    private func updateSlash(text: String, generation mine: Int) {
        let query = String(text.dropFirst())
        let atArgument = query.contains(where: \.isWhitespace)
        if !atArgument, let catalog, catalogKey == scope().key {
            // The command word: the catalog answers at once.
            lastSlash = (text, 1)
            publish(SlashRanking.suggestions(query: query, in: catalog).map { suggestion($0, replaceFrom: 1) })
            return
        }
        isLoading = items.isEmpty
        task = Task { [weak self] in await self?.loadSlash(text: text, atArgument: atArgument, generation: mine) }
    }

    private func loadSlash(text: String, atArgument: Bool, generation mine: Int) async {
        if !atArgument {
            let catalog = await ensureCatalog()
            guard mine == generation else { return }
            if let catalog {
                lastSlash = (text, 1)
                publish(SlashRanking.suggestions(query: String(text.dropFirst()), in: catalog).map { suggestion($0, replaceFrom: 1) })
                return
            }
        }
        try? await sleep(debounce)
        guard mine == generation, !Task.isCancelled else { return }
        let current = scope()
        do {
            let completions = try await service.completeSlash(
                text: text, runtimeID: current.runtimeID, profile: current.profile, cwd: current.cwd
            )
            guard mine == generation else { return }
            lastSlash = (text, completions.replaceFrom)
            publish(completions.items.map { suggestion($0, replaceFrom: completions.replaceFrom) })
        } catch {
            guard mine == generation else { return }
            publish([])
        }
    }

    private func suggestion(_ item: SlashSuggestion, replaceFrom: Int) -> ComposerSuggestion {
        if replaceFrom > 1 {
            return ComposerSuggestion(
                title: item.display, detail: item.meta, kind: .option, insertion: item.text, continuesWithSpace: false
            )
        }
        let kind: ComposerSuggestion.Kind = item.kind == .skill ? .skill : .command
        return ComposerSuggestion(
            title: item.display, detail: item.meta, kind: kind, insertion: "/" + item.text,
            continuesWithSpace: SlashRanking.takesArgument(item.display, in: catalog)
        )
    }

    /// A draft that opens with `/` is highlighted when the catalog says it is a command, even when it came back whole
    /// (a restored draft, a paste) and the list never asked for the catalog. One attempt per scope: a failing server is not
    /// retried on every keystroke.
    private func prefetchCatalogForHighlight(_ draft: String) {
        guard draft.first == "/", catalogKey != scope().key, prefetchedKey != scope().key else { return }
        prefetchedKey = scope().key
        Task { [weak self] in _ = await self?.ensureCatalog() }
    }

    private func ensureCatalog() async -> CommandCatalog? {
        let current = scope()
        if let catalog, catalogKey == current.key { return catalog }
        if let catalogTask { return await catalogTask.value }
        let service = service
        // The task itself stores the catalog, so every waiter wakes to find it in place.
        let task = Task<CommandCatalog?, Never> { [weak self] in
            let loaded = try? await service.commandCatalog(runtimeID: current.runtimeID, profile: current.profile)
            self?.catalogTask = nil
            if let loaded, let self {
                catalog = loaded
                catalogKey = current.key
                catalogRevision += 1
            }
            return loaded
        }
        catalogTask = task
        return await task.value
    }

    // MARK: Mentions

    private func agentSuggestions(for word: String) -> [ComposerSuggestion] {
        BotMentions.suggestions(for: word, in: agents(), active: scope().profile).map { bot in
            ComposerSuggestion(
                title: "@\(BotMentions.tag(for: bot))", detail: bot.meta?.description?.nonEmpty ?? bot.description ?? bot.title,
                kind: .agent, insertion: "@\(BotMentions.tag(for: bot))", continuesWithSpace: true
            )
        }
    }

    private func loadMention(word: String, generation mine: Int) async {
        let local = agentSuggestions(for: word)
        try? await sleep(debounce)
        guard mine == generation, !Task.isCancelled else { return }
        let current = scope()
        isLoading = items.isEmpty
        do {
            let found = try await service.completePath(word: word, runtimeID: current.runtimeID, profile: current.profile, cwd: current.cwd)
            guard mine == generation else { return }
            // A bare `@` also lists the top of the chat's folder (folders, then files) above the server's `@diff`/`@file:` hints.
            let top = word == "@" ? await workspaceTop(scope: current) : []
            guard mine == generation else { return }
            publish(local + top + found.prefix(30).map(Self.suggestion(for:)))
        } catch {
            guard mine == generation else { return }
            publish(local)
        }
    }

    nonisolated static func suggestion(for path: PathSuggestion) -> ComposerSuggestion {
        let kind: ComposerSuggestion.Kind = path.isFolder ? .folder : path.isIncomplete || !path.text.contains(":") ? .reference : .file
        // A folder and a bare prefix keep going (the next completion lists what is inside); a file or `@diff` is finished.
        return ComposerSuggestion(
            title: path.display, detail: path.meta, kind: kind, insertion: path.text,
            continuesWithSpace: !(path.isFolder || path.isIncomplete)
        )
    }

    /// The top of the chat's folder for a bare `@`: its folders (a few), then its files (a few). Silent when the server cannot say.
    private func workspaceTop(scope current: Scope) async -> [ComposerSuggestion] {
        let service = service
        async let folders = try? service.completePath(
            word: "@folder:", runtimeID: current.runtimeID, profile: current.profile, cwd: current.cwd
        )
        async let files = try? service.completePath(
            word: "@file:", runtimeID: current.runtimeID, profile: current.profile, cwd: current.cwd
        )
        let (topFolders, topFiles) = await (folders ?? [], files ?? [])
        return (topFolders.prefix(Self.workspaceFolderLimit) + topFiles.prefix(Self.workspaceFileLimit)).map(Self.suggestion(for:))
    }

    private static let workspaceFolderLimit = 5
    private static let workspaceFileLimit = 6

    private func publish(_ new: [ComposerSuggestion]) {
        isLoading = false
        if new != items { items = new }
    }

    // MARK: Accepting

    /// The draft after accepting `suggestion`. The caller assigns it (which asks for the next suggestions).
    func accepted(_ suggestion: ComposerSuggestion, in draft: String) -> String {
        switch suggestion.kind {
        case .command, .skill:
            return suggestion.insertion + (suggestion.continuesWithSpace ? " " : "")
        case .option:
            // The server counts the column in characters of the typed text.
            let replaceFrom = lastSlash?.replaceFrom ?? 1
            let prefix = String(draft.prefix(replaceFrom))
            return prefix + suggestion.insertion
        case .file, .folder, .reference, .agent:
            guard case let .mention(word)? = trigger ?? ComposerTrigger.detect(in: draft) else { return draft }
            let head = draft.dropLast(word.count)
            return head + suggestion.insertion + (suggestion.continuesWithSpace ? " " : "")
        }
    }
}
