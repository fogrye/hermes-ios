import Foundation
import HermesCore
import Observation

/// State of the Scheduled tab: the jobs of every agent, their run histories and the actions on them.
///
/// The list follows `cron.changed` (coalesced) and a 30 s poll while the tab is on screen; what was loaded stays visible
/// while it refreshes. Writes show their answer at once; a fetch that began before a write never undoes it.
@MainActor
@Observable
final class CronViewModel {

    /// The runs of one job as last fetched.
    struct RunHistory: Equatable {
        var runs: [CronRun] = []
        /// The first fetch is in flight (later refreshes keep the rows on screen).
        var isLoading = false
        var loaded = false
        var failed = false
        /// What the job looked like when this was fetched: a different job state means there may be new runs.
        var signature: String?
    }

    private(set) var jobs: [CronJob] = []
    var loadState: LoadState { live.state }
    private(set) var runHistories: [String: RunHistory] = [:]
    /// Jobs whose "Run Now" request is open (the server answers when the run is over).
    private(set) var triggering: Set<String> = []
    private(set) var cancelling: Set<String> = []
    /// Pause / resume in flight.
    private(set) var changing: Set<String> = []
    var toast: ToastMessage?

    /// What the list took out (Delete) and still offers back: the server hears of it when this window settles.
    @ObservationIgnored let undoWindow: UndoWindow
    @ObservationIgnored private let cron: any CronServicing
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let configuration: Configuration
    @ObservationIgnored private let live: LiveRefresh
    /// Job id → fetches started when a write's answer was applied; a fetch with a ticket up to that is older than the write.
    @ObservationIgnored private var writtenAt: [String: Int] = [:]
    @ObservationIgnored private var deleted: Set<String> = []
    @ObservationIgnored private var runTickets: [String: Int] = [:]
    /// The history refreshes and run watchers in flight (`stop()` cancels them).
    @ObservationIgnored private var historyTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var runWatchers: [String: Task<Void, Never>] = [:]
    /// The jobs the last launch listed, read once when the model is made. They are the list's jobs until the server answers
    /// (stale-while-revalidate: drawn live in the first frame, also when the server is unreachable). Empty on a first
    /// launch with this server.
    @ObservationIgnored let lastLaunchJobs: [CronJob]
    @ObservationIgnored private let snapshot: ListSnapshotPersistence<[CronRowSnapshot]>?
    /// What `snapshot` holds now, so only a change is written.
    @ObservationIgnored private var writtenRows: [CronRowSnapshot]

    struct Configuration {
        /// How long "Job deleted · Undo" stays before the server is asked.
        var undoWindow: Duration = .seconds(5)
        /// A job page's pop transition (a deleted job leaves its row after it).
        var closeDelay: Duration = .milliseconds(350)
        var refreshCoalescing: Duration = .milliseconds(500)
        /// The fallback poll while the tab is visible.
        var pollInterval: Duration = .seconds(30)
        /// While a run is open, its history refreshes this often.
        var runPollInterval: Duration = .seconds(2)
        var cancelPollInterval: Duration = .seconds(1)
        var cancelPolls = 15
        var staleAfter: TimeInterval = 30
        var runsLimit = 50
    }

    init(
        cron: any CronServicing,
        gateway: any GatewayServicing,
        configuration: Configuration = Configuration(),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping () -> Date = Date.init,
        snapshot: ListSnapshotPersistence<[CronRowSnapshot]>? = nil
    ) {
        self.cron = cron
        self.configuration = configuration
        self.sleep = sleep
        self.snapshot = snapshot
        writtenRows = snapshot?.load() ?? []
        lastLaunchJobs = writtenRows.map(\.job)
        jobs = lastLaunchJobs
        undoWindow = UndoWindow(duration: configuration.undoWindow, sleep: sleep)
        live = LiveRefresh(
            gateway: gateway,
            configuration: .init(coalescing: configuration.refreshCoalescing, staleAfter: configuration.staleAfter),
            sleep: sleep, now: now,
            isTrigger: { if case .cronChanged = $0 { true } else { false } }
        )
        live.fetch = { [weak self] _ in await self?.fetch() }
    }

    // MARK: Derived

    var sections: [CronJobSection] { CronJobList.sections(jobs) }

    /// The sections of the loading state (only drawn while the avatars wait): the jobs on hand, or sample jobs on a first
    /// launch with this server.
    func placeholderSections(now: Date) -> [CronJobSection] {
        CronJobList.sections(jobs.isEmpty ? CronPlaceholder.samples(now: now) : jobs)
    }

    func job(id: String) -> CronJob? { jobs.first { $0.id == id } }

    /// The scheduler runs the job, or this app asked it to run now.
    func isRunning(_ job: CronJob) -> Bool { job.isRunning || triggering.contains(job.id) }

    func runHistory(for id: String) -> RunHistory { runHistories[id] ?? RunHistory() }

    // MARK: Lifecycle

    func start() { live.start() }

    func stop() {
        live.stop()
        for task in Array(historyTasks.values) + Array(runWatchers.values) { task.cancel() }
        historyTasks = [:]
        runWatchers = [:]
    }

    func loadIfNeeded() async { await live.loadIfNeeded() }

    func refresh() async { await live.refresh() }

    /// While the Scheduled screen is on screen: refresh what is stale at once, then every `pollInterval` (a backstop
    /// for the `cron.changed` push). Ends with the surrounding task.
    func watch() async {
        await revalidate()
        while !Task.isCancelled {
            do { try await sleep(configuration.pollInterval) } catch { return }
            await fetch()
        }
    }

    func revalidate() async { await live.revalidate() }

    private func fetch() async {
        let ticket = live.beginFetch()
        do {
            let remote = try await cron.cronJobs()
            // A newer fetch already landed: this answer is older data.
            guard live.accept(ticket) else { return }
            let local = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            jobs = remote.compactMap { job in
                if deleted.contains(job.id) { return nil }
                if let wrote = writtenAt[job.id], wrote >= ticket, let mine = local[job.id] { return mine }
                return job
            }
            refreshStaleHistories()
            rememberRows()
        } catch {
            live.fail(error, message: ErrorText.describe(CronFailure.from(error)), hasData: !jobs.isEmpty)
        }
    }

    /// Keeps the jobs' rows for the next launch's loading state.
    private func rememberRows() {
        guard let snapshot else { return }
        let rows = jobs.map(CronRowSnapshot.init)
        guard rows != writtenRows else { return }
        writtenRows = rows
        snapshot.save(rows)
    }

    /// Shows a job the server just answered with, in place (or appends it).
    private func replace(_ job: CronJob) {
        writtenAt[job.id] = live.fetchesStarted
        deleted.remove(job.id)
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.append(job)
        }
        live.markLoaded()
        refreshStaleHistories()
    }

    // MARK: Actions

    func togglePause(_ job: CronJob) async {
        guard changing.insert(job.id).inserted else { return }
        defer { changing.remove(job.id) }
        do {
            let updated = job.isPaused
                ? try await cron.resumeCronJob(id: job.id, profile: job.profile)
                : try await cron.pauseCronJob(id: job.id, profile: job.profile)
            replace(updated)
        } catch {
            report(error)
        }
    }

    /// The job leaves the list at once and "Job deleted · Undo" stays for the length of the undo window; the server is asked
    /// when the window settles (see `UndoWindow`), and a refusal brings the job back with the reason. The job keeps its
    /// schedule until then: one that fires inside the window still runs.
    func delete(_ job: CronJob) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        let history = runHistories[job.id]
        deleted.insert(job.id)
        jobs.remove(at: index)
        runHistories[job.id] = nil
        undoWindow.offer(
            "Job deleted",
            undo: { [weak self] in self?.restore(job, at: index, history: history) },
            commit: { [weak self] in await self?.settleDeletion(of: job, at: index, history: history) }
        )
    }

    /// The job page's own Delete: its screen is closing, so the row leaves the list once the list is in view.
    func delete(closing job: CronJob) {
        Task { [weak self, sleep, closeDelay = configuration.closeDelay] in
            try? await sleep(closeDelay)
            self?.delete(job)
        }
    }

    private func settleDeletion(of job: CronJob, at index: Int, history: RunHistory?) async {
        do {
            try await cron.deleteCronJob(id: job.id, profile: job.profile)
        } catch {
            restore(job, at: index, history: history)
            report(error)
        }
    }

    /// Undo, or a delete the server refused: the job returns to its place.
    private func restore(_ job: CronJob, at index: Int, history: RunHistory?) {
        deleted.remove(job.id)
        guard !jobs.contains(where: { $0.id == job.id }) else { return }
        jobs.insert(job, at: min(index, jobs.count))
        if let history { runHistories[job.id] = history }
    }

    /// Runs the job and waits for the run to end (the server answers then). Meanwhile the run shows up in its history.
    func runNow(_ job: CronJob) async {
        guard !isRunning(job) else { return }
        triggering.insert(job.id)
        runWatchers[job.id]?.cancel()
        runWatchers[job.id] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do { try await sleep(configuration.runPollInterval) } catch { return }
                await loadRuns(for: job.id, profile: job.profile)
            }
        }
        do {
            replace(try await cron.triggerCronJob(id: job.id, profile: job.profile))
        } catch {
            let failure = CronFailure.from(error)
            if failure == .alreadyRunning {
                toast = .info(ErrorText.describe(failure))
            } else {
                report(error)
            }
            await refreshJob(job)
        }
        runWatchers[job.id]?.cancel()
        runWatchers[job.id] = nil
        triggering.remove(job.id)
        await loadRuns(for: job.id, profile: job.profile)
    }

    /// Asks the running attempt to stop and follows the job until it has settled.
    func cancel(_ job: CronJob) async {
        guard cancelling.insert(job.id).inserted else { return }
        defer { cancelling.remove(job.id) }
        do {
            let result = try await cron.cancelCronRun(id: job.id, profile: job.profile)
            guard result.cancelled else {
                toast = .info(result.detail ?? "Nothing is running.")
                await refreshJob(job)
                return
            }
            for _ in 0..<configuration.cancelPolls {
                do { try await sleep(configuration.cancelPollInterval) } catch { return }
                let latest = try await cron.cronJob(id: job.id, profile: job.profile)
                replace(latest)
                if !latest.isRunning, !triggering.contains(job.id) { break }
            }
        } catch {
            report(error)
        }
        await loadRuns(for: job.id, profile: job.profile)
    }

    private func refreshJob(_ job: CronJob) async {
        guard let latest = try? await cron.cronJob(id: job.id, profile: job.profile) else { return }
        replace(latest)
    }

    private func report(_ error: any Error) {
        if (error as? AuthError) == .sessionExpired || error is CancellationError { return }
        toast = .error(ErrorText.describe(CronFailure.from(error)))
    }

    // MARK: Editor support

    func create(_ values: CronEditorValues) async throws -> CronJob {
        let job = try await cron.createCronJob(body: values.createBody(), profile: values.profile)
        replace(job)
        return job
    }

    func update(_ job: CronJob, with values: CronEditorValues) async throws -> CronJob {
        let updated = try await cron.updateCronJob(id: job.id, updates: values.updates(for: job), profile: job.profile)
        replace(updated)
        return updated
    }

    func instantiate(_ blueprint: CronBlueprint, values: [String: String], profile: String?) async throws -> CronJob {
        let job = try await cron.instantiateCronBlueprint(key: blueprint.key, values: values, profile: profile)
        replace(job)
        return job
    }

    /// `local` alone when the host cannot say.
    func deliveryTargets(profile: String?) async -> [CronDeliveryTarget] {
        let targets = (try? await cron.cronDeliveryTargets(profile: profile)) ?? []
        return targets.isEmpty ? [.local] : targets
    }

    func blueprints(profile: String?) async -> [CronBlueprint] {
        (try? await cron.cronBlueprints(profile: profile)) ?? []
    }

    // MARK: Run history

    /// Loads (or silently refreshes) the history of a job on screen.
    func loadRuns(for job: CronJob) async {
        await loadRuns(for: job.id, profile: job.profile)
    }

    private func loadRuns(for id: String, profile: String?) async {
        runTickets[id, default: 0] += 1
        let ticket = runTickets[id] ?? 0
        var history = runHistories[id] ?? RunHistory()
        if !history.loaded {
            history.isLoading = true
            runHistories[id] = history
        }
        do {
            var runs = try await cron.cronRuns(jobID: id, profile: profile, limit: configuration.runsLimit)
            guard ticket == runTickets[id], !deleted.contains(id) else { return }
            if let job = job(id: id) { runs = runs.map { $0.reconciled(with: job) } }
            runHistories[id] = RunHistory(runs: runs, loaded: true, signature: job(id: id).map(Self.signature))
        } catch {
            if (error as? AuthError) == .sessionExpired || ticket != runTickets[id] { return }
            history.isLoading = false
            history.failed = !history.loaded
            runHistories[id] = history
        }
    }

    /// A job whose last run, ledger entry or running state changed may have new runs: its loaded history refreshes. A job
    /// whose Run Now or Cancel is open loads its history itself when that ends (and Run Now polls it meanwhile): a refresh of
    /// ours started in between would take the newer ticket and discard that final load, so the action could return while
    /// the history still showed the run as it was.
    private func refreshStaleHistories() {
        for (id, history) in runHistories where history.loaded {
            guard let job = job(id: id), Self.signature(job) != history.signature, historyTasks[id] == nil,
                !triggering.contains(id), !cancelling.contains(id)
            else { continue }
            historyTasks[id] = Task { [weak self] in
                await self?.loadRuns(for: id, profile: job.profile)
                self?.historyTasks[id] = nil
            }
        }
    }

    nonisolated static func signature(_ job: CronJob) -> String {
        [
            String(job.lastRunAt?.timeIntervalSince1970 ?? 0), job.latestExecution?.id ?? "", String(job.isRunning),
            job.lastStatusText ?? "",
        ].joined(separator: "|")
    }
}

/// What a job's row shows (name, schedule, next and last run, the agent), kept per server for the next launch's loading
/// state (`ListSnapshotPersistence`).
nonisolated struct CronRowSnapshot: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var schedule: String
    var enabled: Bool
    var state: String
    var nextRunAt: Date?
    var lastRunAt: Date?
    var lastStatus: String?
    var profile: String?

    init(_ job: CronJob) {
        id = job.id
        name = job.displayName
        schedule = job.scheduleText
        enabled = job.enabled
        // A run in progress is not one any more when the snapshot is read.
        state = job.state == "running" ? "scheduled" : job.state
        nextRunAt = job.nextRunAt
        lastRunAt = job.lastRunAt
        lastStatus = job.lastStatusText
        profile = job.profile
    }

    var job: CronJob {
        CronJob(
            id: id, name: name, scheduleDisplay: schedule, enabled: enabled, state: state, nextRunAt: nextRunAt, lastRunAt: lastRunAt,
            lastStatusText: lastStatus, profile: profile
        )
    }
}
