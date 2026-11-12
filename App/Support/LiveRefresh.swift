import Foundation
import HermesCore
import Observation

/// Where a tab's data stands. Shared by the Chats, Bots and Scheduled tabs.
enum LoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// The "live list" plumbing every tab repeats: one fetch closure kept fresh by gateway pushes.
///
/// - The first load, pull to refresh, and `revalidate()` when the screen appears (not more often than `staleAfter`).
/// - A coalesced silent refetch on every event `isTrigger` accepts, and after every reconnect (pushes were missed
///   while the socket was down).
/// - Tickets: a fetch applies its answer only if no newer fetch has already landed (`accept`).
///
/// The owner supplies `fetch` (which calls `beginFetch`, `accept` and `fail`) and applies the data itself.
@MainActor
@Observable
final class LiveRefresh {
    struct Configuration {
        var coalescing: Duration
        /// A list fetched less than this long ago is not fetched again when its screen appears.
        var staleAfter: TimeInterval
    }

    private(set) var state: LoadState = .idle

    /// `report` is true for a user-initiated refresh (the owner may toast a failure).
    @ObservationIgnored var fetch: (@MainActor (_ report: Bool) async -> Void)?
    /// Fetches started so far; owners stamp optimistic changes with it.
    @ObservationIgnored private(set) var fetchesStarted = 0
    @ObservationIgnored private(set) var fetchesApplied = 0
    @ObservationIgnored private var lastLoadedAt: Date?
    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let isTrigger: (GatewayEvent.Kind) -> Bool
    @ObservationIgnored private let staleAfter: TimeInterval
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var coalescer: RefreshCoalescer?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var connectionTask: Task<Void, Never>?

    init(
        gateway: any GatewayServicing,
        configuration: Configuration,
        sleep: @escaping Sleep,
        now: @escaping () -> Date,
        isTrigger: @escaping (GatewayEvent.Kind) -> Bool
    ) {
        self.gateway = gateway
        self.isTrigger = isTrigger
        staleAfter = configuration.staleAfter
        self.now = now
        coalescer = RefreshCoalescer(interval: configuration.coalescing, sleep: sleep) { [weak self] in
            await self?.reloadSilently()
        }
    }

    // MARK: Lifecycle

    /// Subscribes to gateway events and connection changes. `onEvent` sees every event (triggers included).
    /// Idempotent.
    func start(onEvent: (@MainActor (GatewayEvent) -> Void)? = nil) {
        guard eventsTask == nil else { return }
        let events = gateway.events()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if isTrigger(event.kind) { coalescer?.request() }
                onEvent?(event)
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
        coalescer?.cancel()
    }

    // MARK: Loading

    /// A silent, coalesced refetch for "something changed elsewhere" signals.
    func request() {
        coalescer?.request()
    }

    /// First load; later calls are no-ops. The state is `.loading` (skeletons) until the first answer.
    func loadIfNeeded() async {
        guard state == .idle else { return }
        state = .loading
        await fetch?(false)
    }

    /// Pull to refresh / retry: keeps what is on screen and replaces it when the server answers.
    func refresh() async {
        if state == .idle || state.isFailed { state = .loading }
        await fetch?(true)
    }

    /// Called whenever the screen appears: cached data stays and is replaced silently when stale; a failed first load
    /// is retried.
    func revalidate() async {
        switch state {
        case .idle:
            await loadIfNeeded()
        case .loading:
            return
        case .failed:
            await refresh()
        case .loaded:
            // Rows kept from the last launch (a failed first fetch leaves them as `.loaded`) have never been fetched.
            if let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < staleAfter { return }
            await fetch?(false)
        }
    }

    private func reloadSilently() async {
        guard state == .loaded else { return }
        await fetch?(false)
    }

    // MARK: For the owner's fetch

    /// An answer to a write counts as data: a list still waiting for its first fetch is no longer empty-loading.
    func markLoaded() {
        if state == .idle || state == .loading { state = .loaded }
    }

    /// Numbers a fetch that is about to start.
    func beginFetch() -> Int {
        fetchesStarted += 1
        return fetchesStarted
    }

    /// True when `ticket` is the newest answer so far (and marks the data loaded); false for an answer that is older
    /// than one already applied.
    func accept(_ ticket: Int) -> Bool {
        guard ticket > fetchesApplied else { return false }
        fetchesApplied = ticket
        state = .loaded
        lastLoadedAt = now()
        return true
    }

    /// Records a failed fetch: a first load without anything to show becomes `.failed(message)`; a refresh keeps what
    /// is shown. Returns whether the failure is worth telling the user (false for sign-out and cancellation).
    @discardableResult
    func fail(_ error: any Error, message: String, hasData: Bool) -> Bool {
        if Self.isCancellation(error) {
            if state == .loading { state = .idle }
            return false
        }
        if (error as? AuthError) == .sessionExpired { return false }
        if state != .loaded { state = hasData ? .loaded : .failed(message) }
        return true
    }

    nonisolated private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
