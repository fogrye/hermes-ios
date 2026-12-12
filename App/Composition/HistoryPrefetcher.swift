import HermesChat
import HermesCore

/// Fills the `TranscriptCache` in the background: after the chat list loads, the pinned chats and the newest few are
/// fetched so that opening them is instant, and after the Bots list loads the same is done for the agents' Bot Chats
/// (hidden sessions the chat list never holds). Low priority, at most `maxConcurrent` requests at a time. Stopped for good
/// when the session ends (`stop()`): what is queued is dropped, what is loading is cancelled and its answer discarded,
/// and nothing is queued afterwards. A request already handed to the dashboard is refused there once it is closed.
@MainActor
final class HistoryPrefetcher {
    /// Pinned chats prefetched at most (pins are back-filled by the server and can be many).
    nonisolated static let pinnedLimit = 10
    /// Newest unpinned chats prefetched.
    nonisolated static let recentLimit = 5

    private let dashboard: any DashboardServicing
    private let cache: TranscriptCache
    private let maxConcurrent: Int
    private var queue: [SessionKey] = []
    private var inflight: Set<SessionKey> = []
    private var workers: [Int: Task<Void, Never>] = [:]
    private var nextWorkerID = 0
    private var isStopped = false

    init(dashboard: any DashboardServicing, cache: TranscriptCache, maxConcurrent: Int = 2) {
        self.dashboard = dashboard
        self.cache = cache
        self.maxConcurrent = max(1, maxConcurrent)
    }

    /// Requests currently on the wire.
    var activeCount: Int { inflight.count }

    /// The chats worth warming for a list in display order: pinned first, then the newest unpinned ones.
    nonisolated static func candidates(in sessions: [SessionSummary]) -> [SessionSummary] {
        Array(sessions.filter(\.pinned).prefix(pinnedLimit)) + Array(sessions.filter { !$0.pinned }.prefix(recentLimit))
    }

    /// The Bot Chats worth warming for a roster, as `candidates(in:)` does for the chat list: the pinned agents' first, then
    /// the most recently active, each group newest first. A hidden agent's Bot Chat is cached when it is opened.
    nonisolated static func botChatCandidates(in bots: [BotProfile]) -> [SessionKey] {
        let chats = bots.filter { !($0.meta?.hidden ?? false) }.compactMap(TranscriptCache.ListedChat.init(botChatOf:))
        let newestFirst = chats.sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
        return (newestFirst.filter(\.pinned).prefix(pinnedLimit) + newestFirst.filter { !$0.pinned }.prefix(recentLimit)).map(\.key)
    }

    /// Queues every session that is neither cached nor already queued or loading. Nothing after `stop()`.
    func prefetch(_ sessions: [SessionSummary]) {
        prefetch(keys: sessions.map(\.key))
    }

    /// `prefetch(_:)` for chats named by their keys (the Bot Chats of the roster).
    func prefetch(keys: [SessionKey]) {
        guard !isStopped, !cache.isPrefetchSuspended else { return }
        for key in keys where !cache.contains(key) { enqueue(key) }
        pump()
    }

    /// A chat screen closed after live events made its copy out of date and dropped it: the copy is fetched again now, not at
    /// the next list refresh (which may come after the app is gone), so the chat opens from the cache next time. It was
    /// opened, so it is stored whatever "Clear Saved Chats" said about the background prefetch.
    func refetch(_ key: SessionKey) {
        guard !isStopped, !cache.contains(key) else { return }
        enqueue(key)
        pump()
    }

    /// The session ended: drops everything queued, abandons what is loading and refuses all later work.
    func stop() {
        isStopped = true
        queue.removeAll()
        for worker in workers.values { worker.cancel() }
        workers.removeAll()
        inflight.removeAll()
    }

    private func enqueue(_ key: SessionKey) {
        guard !inflight.contains(key), !queue.contains(key) else { return }
        queue.append(key)
    }

    private func pump() {
        while workers.count < maxConcurrent, !queue.isEmpty {
            let id = nextWorkerID
            nextWorkerID += 1
            workers[id] = Task(priority: .utility) { [weak self] in await self?.drain(workerID: id) }
        }
    }

    /// One worker: takes jobs until the queue is empty.
    private func drain(workerID: Int) async {
        while !Task.isCancelled, !isStopped, !queue.isEmpty {
            let key = queue.removeFirst()
            inflight.insert(key)
            let rows = try? await dashboard.messages(sessionID: key.id, profile: ProfileScope.normalized(key.profile))
            var projection: ProjectedHistory?
            if let rows { projection = await HistoryProjector.project(rows) }
            // Cancelled (sign-out): the answer belongs to a session that is gone.
            guard !Task.isCancelled, !isStopped else { return }
            inflight.remove(key)
            if let rows, let projection { cache.store(rows, projection: projection, for: key) }
        }
        if !Task.isCancelled { workers[workerID] = nil }
    }
}
