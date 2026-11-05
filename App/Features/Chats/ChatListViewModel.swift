import Foundation
import HermesCore
import Observation

extension SessionSummary {
    /// Shown when the session has no title yet.
    nonisolated static let untitledTitle = "Untitled session"

    nonisolated var displayTitle: String { title ?? Self.untitledTitle }
}

/// State and intents of the Chats tab: paginated recents, server-back-filled pins, local-first pins, search, optimistic mutations.
@MainActor
@Observable
final class ChatListViewModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    struct Configuration {
        var pageSize = 40
        var searchLimit = 50
        var searchDebounce: Duration = .milliseconds(300)
        var refreshCoalescing: Duration = .milliseconds(400)
        /// Rows from the last N of the displayed (date-grouped) list trigger loading the next page.
        var prefetchDistance = 5
        /// A list that was fetched less than this long ago is not fetched again when its screen appears.
        var staleAfter: TimeInterval = 10
    }

    // MARK: Observable state

    /// Every loaded, visible session (server order: recency window, then back-filled pins) with the effective pinned
    /// flag: the server's or a local pin, unless the user unpinned the row (`LocalPinStore`).
    var sessions: [SessionSummary] { loadedRows.map(pins.applying(to:)) }
    /// The same rows as the server sent them (`pinned` is the server flag).
    private var loadedRows: [SessionSummary] = []
    private(set) var loadState: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var canLoadMore = false
    private(set) var isSearchingServer = false
    var toast: ToastMessage?

    var searchText = "" {
        didSet { if searchText != oldValue { searchTextDidChange() } }
    }

    /// Server search result for `query`. Rows here may not be in `sessions` (old sessions), and are still actionable.
    @ObservationIgnored private var serverSearch: (query: String, rows: [SessionSummary])?

    // MARK: Dependencies

    @ObservationIgnored private let dashboard: any DashboardServicing
    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let configuration: Configuration
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    /// Pins of this account; the chat screen shares it (`AppSession.makeChatViewModel`).
    @ObservationIgnored let pins: LocalPinStore

    // MARK: Internals

    @ObservationIgnored private var nextOffset = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    /// The names of the agents whose sessions the list merges, besides the default one: searched one by one.
    @ObservationIgnored var agentProfiles: () -> [String] = { [] }
    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var overlays: [Overlay] = []
    @ObservationIgnored private var coalescer: RefreshCoalescer?
    /// Head fetches started / applied so far. A response is applied only if no newer fetch has already landed.
    @ObservationIgnored private var fetchesStarted = 0
    @ObservationIgnored private var fetchesApplied = 0
    @ObservationIgnored private var lastLoadedAt: Date?
    /// Called with the displayed sessions after every successful first-page fetch (feeds the transcript prefetch).
    @ObservationIgnored var onSessionsLoaded: (([SessionSummary]) -> Void)?

    /// An optimistic change. Incoming server data is passed through every overlay so a fetch that raced the request
    /// cannot resurrect a deleted row or revert a just-made edit. After the request succeeds the overlay stays until
    /// a fetch that *started after* it has been applied (an older in-flight fetch may still carry stale data).
    private struct Overlay {
        let id = UUID()
        let sessionID: String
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
        configuration: Configuration = Configuration(),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        pins: LocalPinStore = .isolated()
    ) {
        self.dashboard = dashboard
        self.gateway = gateway
        self.configuration = configuration
        self.sleep = sleep
        self.now = now
        self.calendar = calendar
        self.pins = pins
        coalescer = RefreshCoalescer(interval: configuration.refreshCoalescing, sleep: sleep) { [weak self] in
            await self?.reloadSilently()
        }
    }

    // MARK: Derived

    /// The rows the list shows: all loaded sessions, or the search result while a query is typed.
    var visibleSessions: [SessionSummary] {
        let loaded = sessions
        let query = trimmedQuery
        guard !query.isEmpty else { return loaded }
        let local = loaded.filter { Self.matches($0, query: query) }
        guard let serverSearch, serverSearch.query == query else { return local }
        let byID = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var merged: [SessionSummary] = []
        for row in serverSearch.rows + local {
            guard seen.insert(row.id).inserted else { continue }
            merged.append(byID[row.id] ?? pins.applying(to: row))
        }
        return merged
    }

    var sections: [SessionSection] { sections(now: now()) }

    /// Sections as of `date` (the view passes its timeline's date so "Today" rolls over at midnight). Pinned rows come
    /// in pin order (see `LocalPinStore.ordered`), every other row keeps the backend order for tie-breaking.
    func sections(now date: Date) -> [SessionSection] {
        DateGrouping.group(pins.ordered(visibleSessions), now: date, calendar: calendar)
    }

    var isSearching: Bool { !trimmedQuery.isEmpty }
    var isEmpty: Bool { visibleSessions.isEmpty }

    private var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    nonisolated static func matches(_ session: SessionSummary, query: String) -> Bool {
        let needle = query.lowercased()
        return session.displayTitle.lowercased().contains(needle) || (session.preview ?? "").lowercased().contains(needle)
    }

    // MARK: Lifecycle

    /// Subscribes to gateway events (title changes, `sessions.changed`) and reconnects. Idempotent.
    func start() {
        guard eventsTask == nil else { return }
        let events = gateway.events()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                handle(event)
            }
        }
        let states = gateway.connectionStates()
        connectionTask = Task { [weak self] in
            var lostConnection = false
            for await state in states {
                guard let self else { return }
                switch state {
                case .reconnecting: lostConnection = true
                case .connected:
                    // Events were missed while the socket was down.
                    if lostConnection { coalescer?.request() }
                    lostConnection = false
                default: break
                }
            }
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
        connectionTask?.cancel()
        connectionTask = nil
        searchTask?.cancel()
        searchTask = nil
        coalescer?.cancel()
    }

    /// A silent, coalesced refetch (no toast on failure): for "something changed elsewhere" signals.
    func requestRefresh() {
        coalescer?.request()
    }

    private func handle(_ event: GatewayEvent) {
        switch event.kind {
        case .sessionsChanged:
            coalescer?.request()
        case let .sessionTitle(storedSessionID, title):
            guard let storedSessionID, let index = loadedRows.firstIndex(where: { $0.id == storedSessionID }) else { return }
            loadedRows[index].title = title.isEmpty ? nil : title
        default:
            break
        }
    }

    // MARK: Loading

    /// First load; later calls are no-ops. Shows skeletons while there is nothing to show yet.
    func loadIfNeeded() async {
        guard loadState == .idle else { return }
        loadState = .loading
        await fetchHead(reportFailureAsToast: false)
    }

    /// Pull to refresh / retry: keeps the current rows on screen and replaces them when the server answers.
    func refresh() async {
        if loadState == .idle || loadState.isFailed { loadState = .loading }
        await fetchHead(reportFailureAsToast: true)
    }

    /// Silent refetch after `sessions.changed`.
    private func reloadSilently() async {
        guard loadState == .loaded else { return }
        await fetchHead(reportFailureAsToast: false)
    }

    /// Called whenever the list screen appears: the cached rows stay on screen and are replaced silently when the
    /// server has something newer (a chat that was just left changed its preview or unread state). Not more often
    /// than `Configuration.staleAfter`; a failed first load is retried.
    func revalidate() async {
        switch loadState {
        case .idle:
            await loadIfNeeded()
        case .loading:
            return
        case .failed:
            await refresh()
        case .loaded:
            guard let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) >= configuration.staleAfter else { return }
            await fetchHead(reportFailureAsToast: false)
        }
    }

    /// Re-fetches the window the user has already scrolled through (first page at minimum).
    private func fetchHead(reportFailureAsToast: Bool) async {
        fetchesStarted += 1
        let ticket = fetchesStarted
        let limit = max(configuration.pageSize, nextOffset)
        do {
            let page = try await dashboard.listSessions(profile: ProfileScope.all, limit: limit, offset: 0)
            // A newer fetch already landed: this answer is older data.
            guard ticket > fetchesApplied else { return }
            fetchesApplied = ticket
            overlays.removeAll { overlay in overlay.completedAfterFetch.map { ticket > $0 } ?? false }
            let rows = visibleRows(from: page.sessions)
            // An identical answer (most `sessions.changed` refetches) must not invalidate the list.
            if rows != loadedRows { loadedRows = rows }
            nextOffset = limit
            canLoadMore = !page.sessions.isEmpty && limit < page.total
            loadState = .loaded
            lastLoadedAt = now()
            onSessionsLoaded?(sessions)
        } catch {
            if Self.isSessionExpiry(error) { return }
            if sessions.isEmpty {
                loadState = .failed("Could not load sessions")
            } else {
                loadState = .loaded
                if reportFailureAsToast { toast = .error("Could not load sessions") }
            }
        }
    }

    /// Infinite scroll: call as rows appear. "Near the end" is judged in display order (pins render first).
    func rowAppeared(_ session: SessionSummary) async {
        guard !isSearching, canLoadMore, !isLoadingMore else { return }
        let displayed = sections.filter { $0.key != .pinned }.flatMap(\.sessions)
        guard displayed.suffix(configuration.prefetchDistance).contains(where: { $0.id == session.id }) else { return }
        await loadMore()
    }

    func loadMore() async {
        guard canLoadMore, !isLoadingMore, loadState == .loaded else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let offset = nextOffset
        do {
            let page = try await dashboard.listSessions(profile: ProfileScope.all, limit: configuration.pageSize, offset: offset)
            var updated = loadedRows
            for row in visibleRows(from: page.sessions) {
                if let index = updated.firstIndex(where: { $0.id == row.id }) {
                    updated[index] = row
                } else {
                    updated.append(row)
                }
            }
            loadedRows = updated
            nextOffset = offset + configuration.pageSize
            canLoadMore = !page.sessions.isEmpty && nextOffset < page.total
        } catch {
            if Self.isSessionExpiry(error) { return }
            toast = .error("Could not load more sessions")
        }
    }

    /// Server rows → what the list may show: no hidden (Bot Chat) or archived rows, in-flight edits applied. The rows
    /// are what the server says right now, so unpin overrides that it has caught up with end here.
    private func visibleRows(from rows: [SessionSummary]) -> [SessionSummary] {
        pins.reconcile(with: rows)
        var result: [SessionSummary] = []
        var seen = Set<String>()
        for var row in rows where !row.hidden && !row.archived && seen.insert(row.id).inserted {
            var removed = false
            for index in overlays.indices where overlays[index].sessionID == row.id {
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

    // MARK: Search

    private func searchTextDidChange() {
        searchTask?.cancel()
        searchTask = nil
        let query = trimmedQuery
        guard !query.isEmpty else {
            serverSearch = nil
            isSearchingServer = false
            return
        }
        isSearchingServer = true
        searchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await sleep(configuration.searchDebounce)
                let rows = try await searchEveryProfile(query)
                guard !Task.isCancelled, trimmedQuery == query else { return }
                serverSearch = (query, visibleRows(from: rows))
            } catch {
                // Cancelled by a newer keystroke, or the server search failed: the local filter keeps working.
            }
            if !Task.isCancelled, trimmedQuery == query { isSearchingServer = false }
        }
    }

    /// Searches the default profile and every other agent (the server's search is per profile) and interleaves the
    /// answers by rank, so each profile's own relevance order survives. A profile that fails to answer is skipped; the
    /// search fails only when none answers.
    private func searchEveryProfile(_ query: String) async throws -> [SessionSummary] {
        let scopes: [String?] = [nil] + agentProfiles().compactMap(ProfileScope.normalized).map { Optional($0) }
        let limit = configuration.searchLimit
        let dashboard = dashboard
        let answers = await withTaskGroup(of: (Int, Result<[SessionSummary], any Error>).self) { group in
            for (index, scope) in scopes.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await dashboard.searchSessions(query: query, profile: scope, limit: limit)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var collected: [(Int, Result<[SessionSummary], any Error>)] = []
            for await answer in group { collected.append(answer) }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let lists = answers.compactMap { try? $0.get() }
        if lists.isEmpty, case let .failure(error)? = answers.first(where: { if case .failure = $0 { true } else { false } }) {
            throw error
        }
        var merged: [SessionSummary] = []
        for rank in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where rank < list.count { merged.append(list[rank]) }
        }
        return Array(merged.prefix(limit))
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
            on: session, failure: "Could not update unread state",
            edit: { $0.unread = unread }, inverse: { $0.unread = previous },
            request: { [dashboard] in
                try await dashboard.setUnread(unread, sessionID: session.id, profile: session.profile)
            }
        )
    }

    func archive(_ session: SessionSummary) async {
        pins.forget(id: session.id)
        await perform(on: session, removes: true, failure: "Archive failed") { [dashboard] in
            try await dashboard.setArchived(true, sessionID: session.id, profile: session.profile)
        }
    }

    func delete(_ session: SessionSummary) async {
        pins.forget(id: session.id)
        await perform(on: session, removes: true, failure: "Delete failed") { [dashboard] in
            try await dashboard.deleteSession(sessionID: session.id, profile: session.profile)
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
    /// on failure undoes exactly this change, leaving concurrent edits and fresher server data alone. (Pins do not go
    /// through here: they are local first and never roll back.)
    private func perform(
        on session: SessionSummary,
        removes: Bool = false,
        failure: String,
        edit: @escaping (inout SessionSummary) -> Void = { _ in },
        inverse: @escaping (inout SessionSummary) -> Void = { _ in },
        request: @Sendable () async throws -> Void
    ) async {
        let loadedIndex = loadedRows.firstIndex { $0.id == session.id }
        let searchIndex = serverSearch?.rows.firstIndex { $0.id == session.id }
        guard loadedIndex != nil || searchIndex != nil else { return }

        let original = loadedIndex.map { loadedRows[$0] } ?? serverSearch?.rows[searchIndex!] ?? session
        let overlay = Overlay(sessionID: session.id, removes: removes, edit: edit)
        overlays.append(overlay)
        if let loadedIndex {
            if removes { loadedRows.remove(at: loadedIndex) } else { edit(&loadedRows[loadedIndex]) }
        }
        if let searchIndex, serverSearch != nil {
            if removes { serverSearch?.rows.remove(at: searchIndex) } else { edit(&serverSearch!.rows[searchIndex]) }
        }

        do {
            try await request()
            if let position = overlays.firstIndex(where: { $0.id == overlay.id }) {
                overlays[position].completedAfterFetch = fetchesStarted
            }
            // Pull the authoritative state, which also retires the overlay.
            coalescer?.request()
        } catch {
            let latest = overlays.first { $0.id == overlay.id }?.latest
            overlays.removeAll { $0.id == overlay.id }
            if removes {
                reinsert(original, latest: latest, loadedIndex: loadedIndex, searchIndex: searchIndex)
            } else {
                if let current = loadedRows.firstIndex(where: { $0.id == session.id }) { inverse(&loadedRows[current]) }
                if let current = serverSearch?.rows.firstIndex(where: { $0.id == session.id }) { inverse(&serverSearch!.rows[current]) }
            }
            if !Self.isSessionExpiry(error) {
                toast = .error(failure)
                coalescer?.request()
            }
        }
    }

    /// Puts a removed row back where it was, with any other in-flight edits applied on top. Prefers the row as the
    /// newest fetch saw it (`latest`) over the snapshot from before the request, so a rollback never shows stale data.
    private func reinsert(_ snapshot: SessionSummary, latest: SessionSummary?, loadedIndex: Int?, searchIndex: Int?) {
        var row = latest ?? snapshot
        for overlay in overlays where overlay.sessionID == row.id && !overlay.removes { overlay.edit(&row) }
        if overlays.contains(where: { $0.sessionID == row.id && $0.removes }) { return }
        if let loadedIndex, !loadedRows.contains(where: { $0.id == row.id }) {
            loadedRows.insert(row, at: min(loadedIndex, loadedRows.count))
        }
        if let searchIndex, let rows = serverSearch?.rows, !rows.contains(where: { $0.id == row.id }) {
            serverSearch?.rows.insert(row, at: min(searchIndex, rows.count))
        }
    }

    nonisolated private static func isSessionExpiry(_ error: any Error) -> Bool {
        (error as? AuthError) == .sessionExpired
    }
}

extension ChatListViewModel.LoadState {
    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}
