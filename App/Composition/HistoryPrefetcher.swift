import HermesCore

/// Fills the `TranscriptCache` in the background: after the chat list loads, the pinned chats and the newest few are
/// fetched so that opening them is instant. Low priority, at most `maxConcurrent` requests at a time, cancelled as a whole
/// on sign-out.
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

    /// Queues every session that is neither cached nor already queued or loading.
    func prefetch(_ sessions: [SessionSummary]) {
        for session in sessions where !cache.contains(SessionKey(session)) {
            enqueue(SessionKey(session), atFront: false)
        }
        pump()
    }

    /// Fetches the transcript again even when it is cached (a chat that changed while it was open).
    func refresh(_ key: SessionKey) {
        enqueue(key, atFront: true)
        pump()
    }

    /// Drops everything queued and abandons what is loading (their answers are discarded).
    func cancelAll() {
        queue.removeAll()
        for worker in workers.values { worker.cancel() }
        workers.removeAll()
        inflight.removeAll()
    }

    private func enqueue(_ key: SessionKey, atFront: Bool) {
        guard !inflight.contains(key), !queue.contains(key) else { return }
        if atFront { queue.insert(key, at: 0) } else { queue.append(key) }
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
        while !Task.isCancelled, !queue.isEmpty {
            let key = queue.removeFirst()
            inflight.insert(key)
            let rows = try? await dashboard.messages(sessionID: key.id, profile: ProfileScope.normalized(key.profile))
            // Cancelled (sign-out): the answer belongs to a session that is gone.
            guard !Task.isCancelled else { return }
            inflight.remove(key)
            if let rows { cache.store(rows, for: key) }
        }
        if !Task.isCancelled { workers[workerID] = nil }
    }
}
