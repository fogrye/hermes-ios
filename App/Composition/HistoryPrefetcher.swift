import HermesChat
import HermesCore

/// Fills the `TranscriptCache` in the background: after the chat list loads, the pinned chats and the newest few are
/// fetched so that opening them is instant. Low priority, at most `maxConcurrent` requests at a time. Stopped for good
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

    /// Queues every session that is neither cached nor already queued or loading. Nothing after `stop()`.
    func prefetch(_ sessions: [SessionSummary]) {
        guard !isStopped, !cache.isPrefetchSuspended else { return }
        for session in sessions where !cache.contains(session.key) { enqueue(session.key) }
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
