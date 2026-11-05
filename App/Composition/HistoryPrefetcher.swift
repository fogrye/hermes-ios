import HermesCore

/// Fills the `TranscriptCache` in the background: after the chat list loads, the pinned chats and the newest few are
/// fetched so that opening them is instant. Low priority, at most `maxConcurrent` requests at a time, cancelled as a whole
/// on sign-out.
@MainActor
final class HistoryPrefetcher {
    struct Job: Equatable {
        var storedID: String
        var profile: String?
    }

    /// Pinned chats prefetched at most (pins are back-filled by the server and can be many).
    nonisolated static let pinnedLimit = 10
    /// Newest unpinned chats prefetched.
    nonisolated static let recentLimit = 5

    private let dashboard: any DashboardServicing
    private let cache: TranscriptCache
    private let maxConcurrent: Int
    private var queue: [Job] = []
    private var inflight: Set<String> = []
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
        for session in sessions where !cache.contains(session.id) {
            enqueue(Job(storedID: session.id, profile: session.profile), atFront: false)
        }
        pump()
    }

    /// Fetches the transcript again even when it is cached (a chat that changed while it was open).
    func refresh(storedID: String, profile: String?) {
        enqueue(Job(storedID: storedID, profile: profile), atFront: true)
        pump()
    }

    /// Drops everything queued and abandons what is loading (their answers are discarded).
    func cancelAll() {
        queue.removeAll()
        for worker in workers.values { worker.cancel() }
        workers.removeAll()
        inflight.removeAll()
    }

    private func enqueue(_ job: Job, atFront: Bool) {
        guard !inflight.contains(job.storedID), !queue.contains(where: { $0.storedID == job.storedID }) else { return }
        if atFront { queue.insert(job, at: 0) } else { queue.append(job) }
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
            let job = queue.removeFirst()
            inflight.insert(job.storedID)
            let rows = try? await dashboard.messages(sessionID: job.storedID, profile: job.profile)
            // Cancelled (sign-out): the answer belongs to a session that is gone.
            guard !Task.isCancelled else { return }
            inflight.remove(job.storedID)
            if let rows { cache.store(rows, for: job.storedID) }
        }
        if !Task.isCancelled { workers[workerID] = nil }
    }
}
