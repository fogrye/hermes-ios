import Foundation
import HermesCore
import Observation

extension SessionSummary {
    /// Shown when the session has no title yet.
    nonisolated static let untitledTitle = "Untitled session"

    nonisolated var displayTitle: String { title ?? Self.untitledTitle }

    /// Session ids are only unique within one profile: the merged list identifies a row by profile and id.
    nonisolated var key: SessionKey { SessionKey(self) }
}

/// State and intents of the Chats tab: paginated recents, server-back-filled pins, local-first pins, search, optimistic mutations.
@MainActor
@Observable
final class ChatListViewModel {
    struct Configuration {
        var pageSize = 40
        /// How many chats one agent's search may answer with (the server's own ceiling is 100).
        var searchLimit = 100
        var searchDebounce: Duration = .milliseconds(200)
        var refreshCoalescing: Duration = .milliseconds(400)
        /// Rows from the last N of the displayed (date-grouped) list trigger loading the next page.
        var prefetchDistance = 5
        /// A list that was fetched less than this long ago is not fetched again when its screen appears.
        var staleAfter: TimeInterval = 10
        /// How long "Chat deleted · Undo" stays before the server is asked.
        var undoWindow: Duration = .seconds(5)
        /// A chat screen's pop transition (a deleted chat leaves its row after it).
        var closeDelay: Duration = .milliseconds(350)
        /// How long a delete waits for the chat's running turn to end after stopping it, and how often it looks.
        var stopTimeout: Duration = .seconds(10)
        var stopPoll: Duration = .milliseconds(300)
    }

    // MARK: Observable state

    /// Every loaded, visible session (server order: recency window, then back-filled pins) with the effective pinned
    /// flag: the server's or a local pin, unless the user unpinned the row (`LocalPinStore`).
    var sessions: [SessionSummary] { loadedRows.map(pins.applying(to:)) }
    /// The same rows as the server sent them (`pinned` is the server flag).
    private var loadedRows: [SessionSummary] = []
    /// Rows the server marks hidden (a bot's Bot Chat) among the last first page: never shown in the list, but they say
    /// which agent owns a session the list lacks (Live Activity, links, tab badges).
    @ObservationIgnored private(set) var hiddenRows: [SessionSummary] = []
    /// Whether any session is loaded (no per-row work, unlike `sessions`).
    var hasRows: Bool { !loadedRows.isEmpty }
    var loadState: LoadState { live.state }
    private(set) var isLoadingMore = false
    private(set) var canLoadMore = false
    private(set) var isSearchingServer = false
    /// The server could not answer the search for the text typed (every agent's request failed or ran out of time): what the
    /// list shows are the loaded chats that match, not every chat. Cleared by the next keystroke and by `retrySearch()`.
    private(set) var searchFailed = false
    var toast: ToastMessage?

    /// Bumped by ⌘K / ⌘F: the list opens its search field.
    var searchRequests = 0

    var searchText = "" {
        didSet { if searchText != oldValue { searchTextDidChange() } }
    }

    /// Server search result for `query`. Rows here may not be in `sessions` (old sessions), and are still actionable.
    @ObservationIgnored private var serverSearch: (query: String, rows: [SessionSummary])?
    /// What a chat is searched by besides its own title and preview: its agent's name, its project, the last message the
    /// transcript cache holds. Set by the session (the list model knows none of these).
    @ObservationIgnored var searchFields: (SessionSummary) -> [String] = { _ in [] }

    // MARK: Dependencies

    @ObservationIgnored let dashboard: any DashboardServicing
    @ObservationIgnored let gateway: any GatewayServicing
    /// Whether a chat's turn runs (the live status; the server's flag until it is known). Set by the session.
    @ObservationIgnored var isTurnRunning: (SessionSummary) -> Bool = { $0.isActive }
    @ObservationIgnored let configuration: Configuration
    @ObservationIgnored let sleep: Sleep
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    /// Pins of this account; the chat screen shares it (`AppSession.makeChatViewModel`).
    @ObservationIgnored let pins: LocalPinStore
    /// What the list took out (delete, archive) and still offers back: the server hears of it when this window settles.
    @ObservationIgnored let undoWindow: UndoWindow
    @ObservationIgnored private let live: LiveRefresh

    // MARK: Internals

    @ObservationIgnored private var nextOffset = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// The names of the agents whose sessions the list merges, besides the default one: searched one by one.
    @ObservationIgnored var agentProfiles: () -> [String] = { [] }
    @ObservationIgnored private var overlays: [Overlay] = []
    /// Called with the displayed sessions after every successful first-page fetch (feeds the transcript prefetch).
    @ObservationIgnored var onSessionsLoaded: (([SessionSummary]) -> Void)?
    /// The first rows the last launch listed (server pin flags), read once when the model is made. They are the list's
    /// rows until the server answers (stale-while-revalidate: drawn live in the first frame, also when the server is
    /// unreachable), and the answer replaces them in place. Empty on a first launch with this server.
    @ObservationIgnored let lastLaunchRows: [SessionSummary]
    @ObservationIgnored private let snapshot: ListSnapshotPersistence<[SessionSummary]>?
    /// What `snapshot` holds now, so only a change is written.
    @ObservationIgnored private var writtenRows: [SessionSummary]
    /// How many rows the snapshot keeps: every chat the saved-chats cache can hold (50 plus the pinned ones).
    nonisolated static let snapshotLimit = 50

    /// An optimistic change. Incoming server data is passed through every overlay so a fetch that raced the request
    /// cannot resurrect a deleted row or revert a just-made edit. After the request succeeds the overlay stays until
    /// a fetch that *started after it* has been applied (an older in-flight fetch may still carry stale data).
    private struct Overlay {
        let id = UUID()
        let key: SessionKey
        let removes: Bool
        let edit: (inout SessionSummary) -> Void
        /// Number of fetches started when the request succeeded; `nil` while in flight.
        var completedAfterFetch: Int?
        /// The newest server row seen while this removal was pending.
        var latest: SessionSummary?
    }

    init(
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        pins: LocalPinStore,
        configuration: Configuration = Configuration(),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        snapshot: ListSnapshotPersistence<[SessionSummary]>? = nil
    ) {
        self.snapshot = snapshot
        lastLaunchRows = snapshot?.load() ?? []
        loadedRows = lastLaunchRows
        writtenRows = lastLaunchRows
        self.dashboard = dashboard
        self.gateway = gateway
        self.configuration = configuration
        self.sleep = sleep
        self.now = now
        self.calendar = calendar
        self.pins = pins
        undoWindow = UndoWindow(duration: configuration.undoWindow, sleep: sleep)
        live = LiveRefresh(
            gateway: gateway,
            configuration: .init(coalescing: configuration.refreshCoalescing, staleAfter: configuration.staleAfter),
            sleep: sleep, now: now,
            isTrigger: { if case .sessionsChanged = $0 { true } else { false } }
        )
        live.fetch = { [weak self] report in await self?.fetchHead(report: report) }
    }

    // MARK: Derived

    /// The rows the list shows: all loaded sessions, or the search result while a query is typed: the server's matches in its
    /// order (each with the snippet it found the words in), then the loaded chats that match as well (what the server's
    /// index does not cover: a project, an agent, the last message).
    var visibleSessions: [SessionSummary] {
        let loaded = sessions
        let words = ChatSearch.words(trimmedQuery)
        guard !words.isEmpty else { return loaded }
        let local = loaded.filter {
            ChatSearch.matches(words: words, in: ChatSearch.fields(of: $0, words: words, extra: searchFields($0)))
        }
        guard let serverSearch, serverSearch.query == trimmedQuery else { return local }
        let byKey = Dictionary(loaded.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<SessionKey>()
        var merged: [SessionSummary] = []
        for row in serverSearch.rows + local {
            let key = row.key
            guard seen.insert(key).inserted else { continue }
            var shown = byKey[key] ?? pins.applying(to: row)
            shown.matchSnippet = row.matchSnippet
            shown.matchRole = row.matchRole
            merged.append(shown)
        }
        return merged
    }

    var sections: [SessionSection] { sections(now: now()) }

    /// Sections as of `date` (the view passes its timeline's date so "Today" rolls over at midnight). Pinned rows come
    /// in pin order (see `LocalPinStore.ordered`), every other row keeps the backend order for tie-breaking.
    func sections(now date: Date) -> [SessionSection] {
        DateGrouping.group(pins.ordered(visibleSessions), now: date, calendar: calendar)
    }

    /// The rows of the loading state (only drawn while the avatars wait): the rows on hand with today's pins, or sample
    /// rows on a first launch with this server.
    func placeholderRows(now date: Date) -> [SessionSummary] {
        if loadedRows.isEmpty { return ChatsPlaceholder.samples(now: date) }
        return pins.ordered(sessions)
    }

    /// `rows` (`placeholderRows`) in the list's date sections.
    func placeholderSections(_ rows: [SessionSummary], now date: Date) -> [SessionSection] {
        DateGrouping.group(rows, now: date, calendar: calendar)
    }

    /// The title of the chat each fork row was branched from, for the rows whose parent is among the loaded ones (a fork
    /// whose parent is not loaded has no entry: its row says "Forked chat").
    func forkParentTitles() -> [SessionKey: String] {
        Self.forkParentTitles(in: loadedRows)
    }

    nonisolated static func forkParentTitles(in rows: [SessionSummary]) -> [SessionKey: String] {
        guard rows.contains(where: { $0.forkParentID != nil }) else { return [:] }
        let titles = Dictionary(rows.compactMap { row in row.title.map { (row.key, $0) } }, uniquingKeysWith: { first, _ in first })
        var result: [SessionKey: String] = [:]
        for row in rows {
            if let parent = row.forkParentID, let title = titles[SessionKey(id: parent, profile: row.profile)] { result[row.key] = title }
        }
        return result
    }

    /// The loaded row of a chat, for screens that name another chat (a fork's parent).
    func knownSession(_ key: SessionKey) -> SessionSummary? {
        loadedRows.first { $0.key == key }
    }

    var isSearching: Bool { !trimmedQuery.isEmpty }
    var isEmpty: Bool { visibleSessions.isEmpty }

    private var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: Lifecycle

    /// Subscribes to gateway events (title changes, `sessions.changed`) and reconnects. Idempotent.
    func start() {
        live.start { [weak self] event in self?.handle(event) }
    }

    func stop() {
        onSessionsLoaded = nil
        live.stop()
        searchTask?.cancel()
        searchTask = nil
    }

    /// A silent, coalesced refetch (no toast on failure): for "something changed elsewhere" signals.
    func requestRefresh() {
        live.request()
    }

    /// A title event names the stored session only (not its profile); every row with that id takes it.
    private func handle(_ event: GatewayEvent) {
        guard case let .sessionTitle(storedSessionID, title) = event.kind, let storedSessionID else { return }
        for index in loadedRows.indices where loadedRows[index].id == storedSessionID {
            loadedRows[index].title = title.isEmpty ? nil : title
        }
    }

    // MARK: Loading

    /// First load; later calls are no-ops. Shows skeletons while there is nothing to show yet.
    func loadIfNeeded() async { await live.loadIfNeeded() }

    /// Pull to refresh / retry: keeps the current rows on screen and replaces them when the server answers.
    func refresh() async { await live.refresh() }

    /// Called whenever the list screen appears: the cached rows stay on screen and are replaced silently when the
    /// server has something newer (a chat that was just left changed its preview or unread state). Not more often
    /// than `Configuration.staleAfter`; a failed first load is retried.
    func revalidate() async { await live.revalidate() }

    /// Re-fetches the window the user has already scrolled through (first page at minimum).
    private func fetchHead(report: Bool) async {
        let ticket = live.beginFetch()
        let limit = max(configuration.pageSize, nextOffset)
        do {
            let page = try await dashboard.listSessions(profile: ProfileScope.all, limit: limit, offset: 0)
            // A newer fetch already landed: this answer is older data.
            guard live.accept(ticket) else { return }
            overlays.removeAll { overlay in overlay.completedAfterFetch.map { ticket > $0 } ?? false }
            let rows = visibleRows(from: page.sessions)
            // An identical answer (most `sessions.changed` refetches) must not invalidate the list.
            if rows != loadedRows { loadedRows = rows }
            hiddenRows = page.sessions.filter(\.hidden)
            nextOffset = limit
            canLoadMore = !page.sessions.isEmpty && limit < page.total
            onSessionsLoaded?(sessions)
            rememberRows()
        } catch {
            if live.fail(error, message: "Couldn't load sessions", hasData: !loadedRows.isEmpty), report, !live.state.isFailed {
                toast = .error("Couldn't load sessions")
            }
        }
    }

    /// Keeps the first rows for the next launch's loading state (pinned rows first, as the list shows them).
    private func rememberRows() {
        guard let snapshot else { return }
        let pinned = loadedRows.filter(\.pinned)
        let rows = Array((pinned + loadedRows.filter { !$0.pinned }).prefix(Self.snapshotLimit))
        guard rows != writtenRows else { return }
        writtenRows = rows
        snapshot.save(rows)
    }

    /// Infinite scroll: the rows whose appearance should load the next page, judged in display order (pins render
    /// first) on the sections the list is showing: the last `prefetchDistance` unpinned rows. Empty while searching.
    func prefetchTrigger(in sections: [SessionSection]) -> Set<SessionKey> {
        guard !isSearching else { return [] }
        var tail: [SessionKey] = []
        for section in sections.reversed() where section.key != .pinned {
            for row in section.sessions.reversed() where tail.count < configuration.prefetchDistance {
                tail.append(row.key)
            }
        }
        return Set(tail)
    }

    /// A row of `prefetchTrigger` appeared.
    func nearEndAppeared() async {
        guard !isSearching, canLoadMore, !isLoadingMore else { return }
        await loadMore()
    }

    func loadMore() async { await loadMore(pageSize: configuration.pageSize) }

    private func loadMore(pageSize: Int) async {
        guard canLoadMore, !isLoadingMore, loadState == .loaded else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let offset = nextOffset
        let startedAt = live.fetchesStarted
        do {
            let page = try await dashboard.listSessions(profile: ProfileScope.all, limit: pageSize, offset: offset)
            // A head fetch that began after this page was asked for has landed since: its rows are fresher.
            let headLanded = live.fetchesApplied > startedAt
            var updated = loadedRows
            for row in visibleRows(from: page.sessions) {
                if let index = updated.firstIndex(where: { $0.key == row.key }) {
                    if !headLanded { updated[index] = row }
                } else {
                    updated.append(row)
                }
            }
            loadedRows = updated
            nextOffset = offset + pageSize
            canLoadMore = !page.sessions.isEmpty && nextOffset < page.total
        } catch {
            if Self.isSessionExpiry(error) { return }
            toast = .error("Couldn't load more sessions")
        }
    }

    /// Server rows → what the list may show: no hidden (Bot Chat) or archived rows, in-flight edits applied. The rows
    /// are what the server says right now, so unpin overrides that it has caught up with end here.
    private func visibleRows(from rows: [SessionSummary]) -> [SessionSummary] {
        pins.reconcile(with: rows)
        var result: [SessionSummary] = []
        var seen = Set<SessionKey>()
        for var row in rows where !row.hidden && !row.archived && seen.insert(row.key).inserted {
            var removed = false
            for index in overlays.indices where overlays[index].key == row.key {
                if overlays[index].removes {
                    removed = true
                    overlays[index].latest = row  // what the server says now; a failed removal is restored from this
                } else {
                    overlays[index].edit(&row)
                }
            }
            if !removed { result.append(row) }
        }
        return result
    }

    // MARK: Projects

    /// The pinned rows, in pin order (the grouped list shows them above the projects, as the date list does above its dates).
    var pinnedRows: [SessionSummary] { pins.ordered(sessions).filter(\.pinned) }

    /// Loads further pages (the server's biggest, 500 rows) until `isComplete` holds, no page is left, or `limit` rows are
    /// loaded: a project whose chats are older than the first page still lists all of them.
    func loadMore(until isComplete: () -> Bool, limit: Int = 2000) async {
        while !isComplete(), canLoadMore, !isLoadingMore, loadedRows.count < limit {
            let before = nextOffset
            await loadMore(pageSize: 500)
            if nextOffset == before { break }
        }
    }

    /// A chat was moved to another folder: its row takes the new folder and branch at once (the next fetch confirms).
    func applyWorkspace(_ move: WorkspaceMove, to session: SessionSummary) {
        guard let index = loadedRows.firstIndex(where: { $0.key == session.key }) else { return }
        loadedRows[index].cwd = move.cwd
        loadedRows[index].gitBranch = move.branch
        loadedRows[index].gitRepoRoot = move.gitRepoRoot
    }

    // MARK: Search

    private func searchTextDidChange() { startSearch(debounced: true) }

    /// Asks every agent again for the text typed, at once: after "Couldn't search", or for a list that was dropped.
    func retrySearch() { startSearch(debounced: false) }

    private func startSearch(debounced: Bool) {
        searchTask?.cancel()
        searchFailed = false
        let query = trimmedQuery
        isSearchingServer = !query.isEmpty
        guard !query.isEmpty else {
            serverSearch = nil
            searchTask = nil
            return
        }
        searchTask = Task { [weak self] in
            guard let self else { return }
            if debounced {
                do { try await sleep(configuration.searchDebounce) } catch { return }
            }
            // The server matches ids and message text, never titles: titles match through the local filter over the
            // loaded rows, so the rest of the list loads alongside the server search.
            async let loaded: Void = loadMore(until: { Task.isCancelled })
            let failed = await searchEveryProfile(query)
            await loaded
            guard !Task.isCancelled, trimmedQuery == query, let failed else { return }
            (searchFailed, isSearchingServer) = (failed, false)
        }
    }

    /// Searches the default profile and every other agent (the server's search is per profile). The rows follow each agent's
    /// answer as it comes (a slow agent never holds the others back), interleaved by rank so each profile's own relevance
    /// order survives. An agent that fails to answer is skipped; the search has failed only when none answers.
    private func searchEveryProfile(_ query: String) async -> Bool? {
        let scopes: [String?] = [nil] + agentProfiles().compactMap(ProfileScope.normalized).map { Optional($0) }
        let limit = configuration.searchLimit
        let dashboard = dashboard
        var answers: [Int: [SessionSummary]] = [:]
        await withTaskGroup(of: (Int, [SessionSummary]?).self) { group in
            for (index, scope) in scopes.enumerated() {
                group.addTask { (index, try? await dashboard.searchSessions(query: query, profile: scope, limit: limit)) }
            }
            for await (index, rows) in group {
                // A newer keystroke (or the end of the search) came: nothing of this query is shown any more.
                guard !Task.isCancelled, trimmedQuery == query else {
                    group.cancelAll()
                    return
                }
                guard let rows else { continue }
                answers[index] = rows
                let lists = answers.sorted { $0.key < $1.key }.map(\.value)
                serverSearch = (query, visibleRows(from: ChatSearch.interleaved(lists, limit: limit)))
            }
        }
        guard !Task.isCancelled, trimmedQuery == query else { return nil }
        return answers.isEmpty
    }

    // MARK: Mutations (optimistic; all but pins roll back with a toast on failure)

    /// Local first: the row is pinned or unpinned on this device at once, and the server request that follows is best
    /// effort. Its failure shows nothing and undoes nothing (see `LocalPinStore`).
    func togglePin(_ session: SessionSummary) async {
        await pins.setPinned(!pins.effectivePinned(session), id: session.id, profile: session.profile, syncingWith: dashboard)
    }

    func setUnread(_ unread: Bool, for session: SessionSummary) async {
        let previous = session.unread
        await perform(
            on: session, failure: "Couldn't update unread state",
            edit: { $0.unread = unread }, inverse: { $0.unread = previous },
            request: { [dashboard] in
                try await dashboard.setUnread(unread, sessionID: session.id, profile: session.profile)
            }
        )
    }

    /// The chat screen has shown the end of the chat: the row is read at once and the server's watermark moves with it
    /// (what Desktop does when it opens a chat; every other client's dot goes too). A chat the list has not loaded is
    /// marked on the server all the same. Nothing is toasted: a failure puts the row back and answers `false`, so the chat
    /// tries again at its next look at the end.
    func markRead(_ key: SessionKey) async -> Bool {
        let request: @Sendable () async throws -> Void = { [dashboard] in
            try await dashboard.setUnread(false, sessionID: key.id, profile: key.profile.isEmpty ? nil : key.profile)
        }
        guard let row = loadedRows.first(where: { $0.key == key }) ?? serverSearch?.rows.first(where: { $0.key == key }) else {
            return (try? await request()) != nil
        }
        return await perform(
            on: row, failure: nil, edit: { $0.unread = false }, inverse: { [previous = row.unread] in $0.unread = previous },
            request: request
        )
    }

    /// The row leaves the list at once and "Chat archived · Undo" stays for the length of the undo window; the server is
    /// asked when the window settles (see `UndoWindow`). The pin goes with an archive that happened, not before.
    func archive(_ session: SessionSummary) {
        remove(session, message: "Chat archived", failure: "Archive failed") { [dashboard] in
            try await dashboard.setArchived(true, sessionID: session.id, profile: session.profile)
        }
    }

    /// `delete(_:)` for a chat known by its key (the chat screen's own Delete).
    func delete(key: SessionKey) {
        delete(knownSession(key) ?? SessionSummary(id: key.id, profile: key.profile.isEmpty ? nil : key.profile))
    }

    /// The chat screen's own Delete: its screen is closing, so the row leaves the list once the list is in view (a row that
    /// vanished under the pop transition would go unseen, and the toast would come from nowhere).
    func delete(closing key: SessionKey) {
        Task { [weak self, sleep, closeDelay = configuration.closeDelay] in
            try? await sleep(closeDelay)
            self?.delete(key: key)
        }
    }

    /// Empty or whitespace-only titles clear the title.
    func rename(_ session: SessionSummary, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = session.title
        await perform(
            on: session, failure: "Rename failed",
            edit: { $0.title = trimmed.isEmpty ? nil : trimmed }, inverse: { $0.title = previous },
            request: { [dashboard] in
                try await dashboard.rename(sessionID: session.id, title: trimmed.isEmpty ? nil : trimmed, profile: session.profile)
            }
        )
    }

    /// Applies the change to every place the row lives (loaded pages and the search result), sends the request, and
    /// on failure undoes exactly this change, leaving concurrent edits and fresher server data alone. `failure` is the
    /// toast of that failure (`nil`: silent). Answers whether the server took the change. (Pins do not go
    /// through here: they are local first and never roll back; removals go through `remove`.)
    @discardableResult
    private func perform(
        on session: SessionSummary,
        failure: String?,
        edit: @escaping (inout SessionSummary) -> Void,
        inverse: @escaping (inout SessionSummary) -> Void,
        request: @Sendable () async throws -> Void
    ) async -> Bool {
        let key = session.key
        let loadedIndex = loadedRows.firstIndex { $0.key == key }
        let searchIndex = serverSearch?.rows.firstIndex { $0.key == key }
        guard loadedIndex != nil || searchIndex != nil else { return false }

        let overlay = Overlay(key: key, removes: false, edit: edit)
        overlays.append(overlay)
        if let loadedIndex { edit(&loadedRows[loadedIndex]) }
        if let searchIndex, serverSearch != nil { edit(&serverSearch!.rows[searchIndex]) }

        do {
            try await request()
            if let position = overlays.firstIndex(where: { $0.id == overlay.id }) {
                overlays[position].completedAfterFetch = live.fetchesStarted
            }
            // Pull the authoritative state, which also retires the overlay.
            live.request()
            return true
        } catch {
            overlays.removeAll { $0.id == overlay.id }
            if let current = loadedRows.firstIndex(where: { $0.key == key }) { inverse(&loadedRows[current]) }
            if let current = serverSearch?.rows.firstIndex(where: { $0.key == key }) { inverse(&serverSearch!.rows[current]) }
            if !Self.isSessionExpiry(error) {
                if let failure { toast = .error(failure) }
                live.request()
            }
            return false
        }
    }

    // MARK: Removals (delete, archive): taken out now, sent when the undo window settles

    /// A row taken out of the list and where it stood, so Undo and a failed request put it back in place.
    private struct Staged {
        let overlayID: UUID
        let original: SessionSummary
        let loadedIndex: Int?
        let searchIndex: Int?
    }

    func remove(
        _ session: SessionSummary, message: String, failure: String, request: @escaping @Sendable () async throws -> Void
    ) {
        let staged = stage(removing: session)
        undoWindow.offer(
            message,
            undo: { [weak self] in self?.restore(staged) },
            commit: { [weak self] in await self?.settle(staged, failure: failure, request: request) }
        )
    }

    /// Hides the row everywhere it lives. The removal overlay keeps a refetch that still lists it from bringing it back
    /// while the change is open.
    private func stage(removing session: SessionSummary) -> Staged {
        let key = session.key
        let loadedIndex = loadedRows.firstIndex { $0.key == key }
        let searchIndex = serverSearch?.rows.firstIndex { $0.key == key }
        let original = loadedIndex.map { loadedRows[$0] } ?? searchIndex.flatMap { serverSearch?.rows[$0] } ?? session
        let overlay = Overlay(key: key, removes: true, edit: { _ in })
        overlays.append(overlay)
        if let loadedIndex { loadedRows.remove(at: loadedIndex) }
        if let searchIndex { serverSearch?.rows.remove(at: searchIndex) }
        return Staged(overlayID: overlay.id, original: original, loadedIndex: loadedIndex, searchIndex: searchIndex)
    }

    /// The window ended (or was flushed): the server is asked. A failure puts the row back and says so.
    private func settle(_ staged: Staged, failure: String, request: @Sendable () async throws -> Void) async {
        do {
            try await request()
            pins.forget(staged.original.key)
            if let position = overlays.firstIndex(where: { $0.id == staged.overlayID }) {
                overlays[position].completedAfterFetch = live.fetchesStarted
            }
            // Pull the authoritative state, which also retires the overlay.
            live.request()
        } catch {
            restore(staged)
            if !Self.isSessionExpiry(error) {
                toast = .error(failure)
                live.request()
            }
        }
    }

    /// Undo, or a request that failed: the row returns to its place.
    private func restore(_ staged: Staged) {
        let latest = overlays.first { $0.id == staged.overlayID }?.latest
        overlays.removeAll { $0.id == staged.overlayID }
        reinsert(staged.original, latest: latest, loadedIndex: staged.loadedIndex, searchIndex: staged.searchIndex)
    }

    /// Puts a removed row back where it was, with any other in-flight edits applied on top. Prefers the row as the
    /// newest fetch saw it (`latest`) over the snapshot from before the request, so a rollback never shows stale data.
    private func reinsert(_ snapshot: SessionSummary, latest: SessionSummary?, loadedIndex: Int?, searchIndex: Int?) {
        var row = latest ?? snapshot
        let key = row.key
        for overlay in overlays where overlay.key == key && !overlay.removes { overlay.edit(&row) }
        if overlays.contains(where: { $0.key == key && $0.removes }) { return }
        if let loadedIndex, !loadedRows.contains(where: { $0.key == key }) {
            loadedRows.insert(row.withoutSearchMatch, at: min(loadedIndex, loadedRows.count))
        }
        if let searchIndex, let rows = serverSearch?.rows, !rows.contains(where: { $0.key == key }) {
            serverSearch?.rows.insert(row, at: min(searchIndex, rows.count))
        }
    }

    nonisolated private static func isSessionExpiry(_ error: any Error) -> Bool {
        (error as? AuthError) == .sessionExpired
    }
}

/// The chips above the Chats list. Waiting and running come from live status the view reads (`AwaitingInput`), so the
/// filter is a pure function of the rows and two predicates.
nonisolated enum ChatFilter: String, CaseIterable, Codable, Sendable {
    case all, waiting, running, unread

    var title: String {
        switch self {
        case .all: "All"
        case .waiting: "Waiting"
        case .running: "Running"
        case .unread: "Unread"
        }
    }

    /// What a project's header counts while the filter is on ("2 waiting"); `nil` for the filter that keeps every chat.
    var noun: String? {
        self == .all ? nil : title.lowercased()
    }

    /// What the list says when nothing passes the filter.
    var emptyTitle: String {
        switch self {
        case .all: "No chats yet"
        case .waiting: "Nothing waiting"
        case .running: "Nothing running"
        case .unread: "Nothing unread"
        }
    }

    var emptyMessage: String {
        switch self {
        case .all: ""
        case .waiting: "No chat is waiting for your answer."
        case .running: "No chat has a reply running."
        case .unread: "Every chat is read."
        }
    }

    func includes(_ row: SessionSummary, isWaiting: Bool, isRunning: Bool) -> Bool {
        switch self {
        case .all: true
        case .waiting: isWaiting
        case .running: isRunning
        case .unread: row.unread
        }
    }

    /// Whether a chip of the board's row is shown: All always; Waiting and Running only with at least one eligible chat
    /// (`count` is 0 while the live status is unknown) or while selected, so the control in use never vanishes.
    static func chipIsVisible(_ chip: Self, count: Int, selected: Bool) -> Bool {
        chip == .all || selected || count > 0
    }

    /// `rows` the filter keeps, in their order.
    func apply(
        to rows: [SessionSummary], waiting: (SessionSummary) -> Bool, running: (SessionSummary) -> Bool
    ) -> [SessionSummary] {
        self == .all ? rows : rows.filter { includes($0, isWaiting: waiting($0), isRunning: running($0)) }
    }

    /// `sections` with the rows the filter keeps; a section left empty goes, the others keep their order.
    func apply(
        to sections: [SessionSection], waiting: (SessionSummary) -> Bool, running: (SessionSummary) -> Bool
    ) -> [SessionSection] {
        guard self != .all else { return sections }
        return sections.compactMap { section in
            var kept = section
            kept.sessions = apply(to: section.sessions, waiting: waiting, running: running)
            return kept.sessions.isEmpty ? nil : kept
        }
    }
}

/// What narrows the Chats list: one status chip, or one project chip (the two are exclusive, the board's chip row). It
/// applies first, to the pinned rows and every other row alike; grouping, search and the counts all read the result.
nonisolated struct ChatListFilter: Codable, Equatable, Sendable {
    var status: ChatFilter = .all
    /// The tree node whose chats the list keeps.
    var projectID: String?

    var isOn: Bool { status != .all || projectID != nil }

    /// `rows` that pass `status` and, when `projectID` is set, `inProject`.
    func apply(
        to rows: [SessionSummary],
        waiting: (SessionSummary) -> Bool,
        running: (SessionSummary) -> Bool,
        inProject: (SessionSummary) -> Bool
    ) -> [SessionSummary] {
        let kept = status.apply(to: rows, waiting: waiting, running: running)
        return projectID == nil ? kept : kept.filter(inProject)
    }
}

extension ChatListViewModel {
    /// Where the words of `query` occur in `text` (case and accents ignored): the marks drawn in a result.
    nonisolated static func highlightRanges(in text: String, query: String) -> [Range<String.Index>] {
        ChatSearch.ranges(of: ChatSearch.words(query), in: text)
    }

    /// "3 chats · 2 agents" over the rows the search shows, with " · searching…" while the agents' answers are on their way.
    /// `filter` names the chip that narrows the results ("· Waiting"), so a search never hides chats silently; `limit` is the
    /// most chats one search brings ("100+ chats": more may exist); `failed` says the server could not search every chat, so
    /// these are the ones already loaded.
    nonisolated static func searchStatus(
        rows: [SessionSummary], searching: Bool, filter: String? = nil, limit: Int? = nil, failed: Bool = false
    ) -> String {
        let agents = Set(rows.map { ProfileScope.normalized($0.profile) ?? "" }).count
        let count = limit.map { rows.count >= $0 } == true ? "\(rows.count)+" : "\(rows.count)"
        var text = "\(count) \(rows.count == 1 ? "chat" : "chats") · \(agents) \(agents == 1 ? "agent" : "agents")"
        if let filter { text += " · \(filter)" }
        if failed { text += " · loaded chats only" }
        return searching ? text + " · searching…" : text
    }
}
