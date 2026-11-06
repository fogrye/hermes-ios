import Foundation
import HermesCore
import Observation

/// Filters memory entries by a search text: every word has to occur in the entry's text (case and accents ignored).
nonisolated enum MemorySearch {
    static func matches(_ entry: MemoryEntry, query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { entry.text.localizedStandardContains($0) }
    }

    static func filter(_ entries: [MemoryEntry], query: String) -> [MemoryEntry] {
        entries.filter { matches($0, query: query) }
    }
}

/// One agent's memory: the entries of its two built-in files with their budgets, the switches that load them into chats,
/// the external provider, and Clear. Edits and deletes act on the server's entry ids, which carry a digest of the entry's
/// text, so a change made meanwhile (by the agent itself, another device, Desktop) is refused instead of overwritten.
///
/// The model lives as long as the signed-in session (`AppSession.memoryModel(for:)`): reopening the screen shows what it
/// last knew at once while the lists are refreshed silently.
@MainActor
@Observable
final class MemoryViewModel {
    /// The agent's profile name.
    let name: String

    // MARK: Loaded facts

    /// Both files' entries, `MEMORY.md` first; `nil` until the first answer.
    private(set) var entries: [MemoryEntry]?
    private(set) var settings: MemorySettings?
    private(set) var status: MemoryStatus?
    private(set) var loadState: LoadState = .idle

    // MARK: Screen state

    var query = ""
    var toast: ToastMessage?
    /// The entry the user asked to delete (the confirmation dialog shows it).
    var pendingDeletion: MemoryEntry?
    /// The file the user asked to clear (the confirmation dialog shows it).
    var pendingReset: MemoryFile?
    private(set) var isResetting = false
    private(set) var isSelectingProvider = false

    // MARK: Dependencies

    @ObservationIgnored private let memory: any MemoryServicing
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let staleAfter: TimeInterval
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var lastLoadedAt: Date?
    /// Bumped by every local change; a fetch that started before one never overwrites what the change shows.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var changesInFlight = 0

    init(
        name: String, memory: any MemoryServicing, now: @escaping () -> Date = Date.init, staleAfter: TimeInterval = 30
    ) {
        self.name = name
        self.memory = memory
        self.now = now
        self.staleAfter = staleAfter
    }

    /// The scope of REST requests about this agent.
    var scope: String? { ProfileScope.normalized(name) }
    var hasLoaded: Bool { entries != nil }

    // MARK: Derived

    func entries(in file: MemoryFile) -> [MemoryEntry] { (entries ?? []).filter { $0.file == file } }

    /// What the search shows of `file`.
    func visibleEntries(in file: MemoryFile) -> [MemoryEntry] { MemorySearch.filter(entries(in: file), query: query) }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var hasMatches: Bool { MemoryFile.allCases.contains { !visibleEntries(in: $0).isEmpty } }

    func limit(of file: MemoryFile) -> Int { settings?.limit(of: file) ?? file.defaultCharacterLimit }

    func usage(of file: MemoryFile) -> MemoryUsage {
        MemoryUsage(texts: entries(in: file).map(\.text), limit: limit(of: file))
    }

    func isEnabled(_ file: MemoryFile) -> Bool { settings?.isEnabled(file) ?? true }

    /// The provider as the screen names it: the active external one, or built-in memory only.
    var providerTitle: String {
        guard let active = status?.active ?? settings?.provider, !active.isEmpty else { return "Built-in only" }
        return active
    }

    /// Whether the provider that is selected can load (`nil` while unknown or for built-in memory only).
    var providerReadiness: MemoryProviderStatus.Readiness? { status?.activeProvider?.readiness }

    // MARK: Loading

    /// Fetches the entries, the settings and the provider status (each request fails independently; whatever answered is
    /// shown). A load already in flight is joined, and keeps going when the screen that asked for it disappears.
    func load() async {
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await fetch()
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    /// For the screen's appearance: what is shown stays and is refreshed silently when older than `staleAfter`.
    func revalidate() async {
        if let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < staleAfter { return }
        await load()
    }

    private func fetch() async {
        if entries == nil { loadState = .loading }
        let scope = scope, memory = memory
        let startedAt = changeCount
        async let listed = Self.list(memory, scope: scope)
        async let loadedSettings = try? memory.memorySettings(profile: scope)
        async let loadedStatus = try? memory.memoryStatus(profile: scope)
        let (result, newSettings, newStatus) = await (listed, loadedSettings, loadedStatus)

        let unchanged = changeCount == startedAt && changesInFlight == 0
        if unchanged, let newSettings { settings = newSettings }
        if let newStatus { status = newStatus }
        switch result {
        case let .success(list):
            if unchanged {
                entries = await Self.withFullText(list, memory: memory, scope: scope)
                lastLoadedAt = now()
            }
            loadState = .loaded
        case let .failure(error):
            // Nothing to show yet: say why. A refresh that failed behind data that is already there stays silent.
            if entries == nil {
                loadState = .failed(ErrorText.describe(error, subject: "agent"))
            } else {
                loadState = .loaded
            }
        }
    }

    private static func list(_ memory: any MemoryServicing, scope: String?) async -> Result<[MemoryEntry], any Error> {
        do { return .success(try await memory.memoryEntries(profile: scope)) } catch { return .failure(error) }
    }

    /// A fetch that starts now: one already in flight may predate a change, so it is awaited and another one runs.
    func reload() async {
        if let loadTask { await loadTask.value }
        loadTask = nil
        await load()
    }

    /// The graph cuts long entries; the ones it cut are read whole, so budgets add up and editing starts from the text.
    private static func withFullText(_ list: [MemoryEntry], memory: any MemoryServicing, scope: String?) async -> [MemoryEntry] {
        let cut = list.filter(\.isTruncated)
        guard !cut.isEmpty else { return list }
        let full = await withTaskGroup(of: (String, String?).self) { group in
            for entry in cut {
                group.addTask { (entry.id, try? await memory.memoryEntryText(id: entry.id, profile: scope)) }
            }
            var texts: [String: String] = [:]
            for await (id, text) in group { if let text { texts[id] = text } }
            return texts
        }
        return list.map { entry in
            var entry = entry
            if let text = full[entry.id] { entry.text = text }
            return entry
        }
    }

    // MARK: Delete

    func requestDelete(_ entry: MemoryEntry) { pendingDeletion = entry }

    /// Deletes the entry (after the confirmation). It leaves the list at once; a refusal puts the list right again.
    func confirmDelete() async {
        guard let entry = pendingDeletion else { return }
        pendingDeletion = nil
        beginChange()
        entries?.removeAll { $0.id == entry.id }
        do {
            try await memory.deleteMemoryEntry(id: entry.id, profile: scope)
            endChange()
        } catch MemoryError.entryChanged {
            endChange()
            toast = .error("That memory changed on Hermes, so nothing was deleted. Check it and try again.")
        } catch {
            endChange()
            toast = .error("Couldn't delete the memory. \(ErrorText.describe(error, subject: "memory"))")
        }
        await reload()
    }

    // MARK: Switches

    /// Turns `file` on or off for chats. The switch moves at once; a refusal moves it back with a toast.
    func setEnabled(_ file: MemoryFile, _ enabled: Bool) async {
        guard var current = settings, current.isEnabled(file) != enabled else { return }
        let before = current
        if file == .memory { current.memoryEnabled = enabled } else { current.userProfileEnabled = enabled }
        beginChange()
        settings = current
        do {
            try await memory.setMemoryFile(file, enabled: enabled, profile: scope)
            endChange()
        } catch {
            endChange()
            settings = before
            toast = .error("Couldn't change the setting. \(ErrorText.describe(error, subject: "agent"))")
        }
    }

    // MARK: Clear

    func requestReset(_ file: MemoryFile) { pendingReset = file }

    /// Deletes the whole file (after the confirmation).
    func confirmReset() async {
        guard let file = pendingReset else { return }
        pendingReset = nil
        guard !isResetting else { return }
        isResetting = true
        beginChange()
        defer { isResetting = false }
        do {
            let target: MemoryResetTarget = file == .memory ? .memory : .user
            _ = try await memory.resetMemory(target, profile: scope)
            endChange()
            entries?.removeAll { $0.file == file }
            toast = .info("Cleared \(file.fileName).")
        } catch {
            endChange()
            toast = .error("Couldn't clear \(file.fileName). \(ErrorText.describe(error, subject: "agent"))")
        }
        await reload()
    }

    // MARK: Provider

    /// Selects an external provider, or built-in memory only (`""`).
    func selectProvider(_ providerName: String) async {
        guard !isSelectingProvider else { return }
        isSelectingProvider = true
        defer { isSelectingProvider = false }
        do {
            try await memory.selectMemoryProvider(providerName, profile: scope)
            toast = .info(providerName.isEmpty ? "Using built-in memory only." : "Using \(providerName).")
        } catch {
            toast = .error(ErrorText.describe(error, subject: "provider"))
        }
        await reloadProviderState()
    }

    /// Re-reads what a provider change moves: its status and the configured provider.
    func reloadProviderState() async {
        let scope = scope
        async let newStatus = try? memory.memoryStatus(profile: scope)
        async let newSettings = try? memory.memorySettings(profile: scope)
        let (loadedStatus, loadedSettings) = await (newStatus, newSettings)
        if let loadedStatus { status = loadedStatus }
        if let loadedSettings, changesInFlight == 0 { settings = loadedSettings }
    }

    // MARK: Editors

    /// The editor of one entry. `fileIndex` is its position among its file's entries, which is how a conflict finds the
    /// entry again when its text was changed elsewhere.
    func makeEditor(for entry: MemoryEntry) -> MemoryEntryEditorViewModel {
        let siblings = entries(in: entry.file)
        let editor = MemoryEntryEditorViewModel(
            entry: entry,
            fileIndex: siblings.firstIndex { $0.id == entry.id } ?? 0,
            otherTexts: siblings.filter { $0.id != entry.id }.map(\.text),
            limit: limit(of: entry.file),
            profile: scope,
            memory: memory
        )
        editor.onSaved = { [weak self] newText in
            guard let self else { return }
            if let index = entries?.firstIndex(where: { $0.id == entry.id }) { entries?[index].text = newText }
            toast = .info("Memory saved.")
            Task { await self.reload() }
        }
        return editor
    }

    func makeProviderModel(for provider: MemoryProviderStatus) -> MemoryProviderViewModel {
        let model = MemoryProviderViewModel(provider: provider, active: status?.active == provider.name, profile: scope, memory: memory)
        model.onChanged = { [weak self] in await self?.reloadProviderState() }
        return model
    }

    // MARK: Change bookkeeping

    private func beginChange() {
        changeCount += 1
        changesInFlight += 1
    }

    private func endChange() {
        changesInFlight -= 1
        changeCount += 1
    }

    /// Cancels a load in flight (the session ended).
    func stop() {
        loadTask?.cancel()
        loadTask = nil
    }
}
