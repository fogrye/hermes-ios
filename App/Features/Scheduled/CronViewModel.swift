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
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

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
    private(set) var loadState: LoadState = .idle
    private(set) var runHistories: [String: RunHistory] = [:]
    /// Jobs whose "Run Now" request is open (the server answers when the run is over).
    private(set) var triggering: Set<String> = []
    private(set) var cancelling: Set<String> = []
    /// Pause / resume in flight.
    private(set) var changing: Set<String> = []
    var searchText = ""
    var toast: ToastMessage?

    @ObservationIgnored private let cron: any CronServicing
    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let configuration: Configuration
    @ObservationIgnored private var coalescer: RefreshCoalescer?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var fetchesStarted = 0
    @ObservationIgnored private var fetchesApplied = 0
    /// Job id → fetches started when a write's answer was applied; a fetch with a ticket up to that is older than the write.
    @ObservationIgnored private var writtenAt: [String: Int] = [:]
    @ObservationIgnored private var deleted: Set<String> = []
    @ObservationIgnored private var runTickets: [String: Int] = [:]
    @ObservationIgnored private var runLoads: Set<String> = []
    @ObservationIgnored private var lastLoadedAt: Date?
    /// Gateway events consumed so far; lets tests wait for "all delivered".
    @ObservationIgnored private(set) var eventsHandled = 0

    struct Configuration {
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
        now: @escaping () -> Date = Date.init
    ) {
        self.cron = cron
        self.gateway = gateway
        self.configuration = configuration
        self.sleep = sleep
        self.now = now
        coalescer = RefreshCoalescer(interval: configuration.refreshCoalescing, sleep: sleep) { [weak self] in
            await self?.reloadSilently()
        }
    }

    // MARK: Derived

    var sections: [CronJobSection] { CronJobList.sections(jobs, query: searchText) }

    func job(id: String) -> CronJob? { jobs.first { $0.id == id } }

    /// The scheduler runs the job, or this app asked it to run now.
    func isRunning(_ job: CronJob) -> Bool { job.isRunning || triggering.contains(job.id) }

    func runHistory(for id: String) -> RunHistory { runHistories[id] ?? RunHistory() }

    // MARK: Lifecycle

    func start() {
        guard eventsTask == nil else { return }
        let events = gateway.events()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if case .cronChanged = event.kind { coalescer?.request() }
                eventsHandled += 1
            }
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
        coalescer?.cancel()
    }

    func loadIfNeeded() async {
        guard loadState == .idle else { return }
        loadState = .loading
        await fetch(showFailure: true)
    }

    func refresh() async {
        if loadState == .idle { loadState = .loading }
        await fetch(showFailure: jobs.isEmpty)
    }

    /// While the Scheduled screen is on screen: refresh what is stale at once, then every `pollInterval` (a backstop
    /// for the `cron.changed` push). Ends with the surrounding task.
    func watch() async {
        await revalidate()
        while !Task.isCancelled {
            do { try await sleep(configuration.pollInterval) } catch { return }
            await fetch(showFailure: false)
        }
    }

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
            await fetch(showFailure: false)
        }
    }

    private func reloadSilently() async {
        guard loadState == .loaded else { return }
        await fetch(showFailure: false)
    }

    private func fetch(showFailure: Bool) async {
        fetchesStarted += 1
        let ticket = fetchesStarted
        do {
            let remote = try await cron.cronJobs()
            // A newer fetch already landed: this answer is older data.
            guard ticket > fetchesApplied else { return }
            fetchesApplied = ticket
            let local = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            jobs = remote.compactMap { job in
                if deleted.contains(job.id) { return nil }
                if let wrote = writtenAt[job.id], wrote >= ticket, let mine = local[job.id] { return mine }
                return job
            }
            loadState = .loaded
            lastLoadedAt = now()
            refreshStaleHistories()
        } catch {
            if (error as? AuthError) == .sessionExpired { return }
            if showFailure && jobs.isEmpty {
                loadState = .failed(CronFailure.from(error).text)
            } else if loadState == .loading {
                loadState = .loaded
            }
        }
    }

    /// Shows a job the server just answered with, in place (or appends it).
    private func replace(_ job: CronJob) {
        writtenAt[job.id] = fetchesStarted
        deleted.remove(job.id)
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.append(job)
        }
        if loadState == .idle || loadState == .loading { loadState = .loaded }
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

    /// The job disappears at once; a failed delete brings it back with the reason.
    @discardableResult
    func delete(_ job: CronJob) async -> Bool {
        deleted.insert(job.id)
        jobs.removeAll { $0.id == job.id }
        runHistories[job.id] = nil
        do {
            try await cron.deleteCronJob(id: job.id, profile: job.profile)
            return true
        } catch {
            deleted.remove(job.id)
            jobs.append(job)
            report(error)
            return false
        }
    }

    /// Runs the job and waits for the run to end (the server answers then). Meanwhile the run shows up in its history.
    func runNow(_ job: CronJob) async {
        guard !isRunning(job) else { return }
        triggering.insert(job.id)
        let watcher = Task { [weak self] in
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
                toast = .info(failure.text)
            } else {
                report(error)
            }
            await refreshJob(job)
        }
        watcher.cancel()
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
        toast = .error(CronFailure.from(error).text)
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
            let runs = try await cron.cronRuns(jobID: id, profile: profile, limit: configuration.runsLimit)
            guard ticket == runTickets[id], !deleted.contains(id) else { return }
            runHistories[id] = RunHistory(runs: runs, loaded: true, signature: job(id: id).map(Self.signature))
        } catch {
            if (error as? AuthError) == .sessionExpired || ticket != runTickets[id] { return }
            history.isLoading = false
            history.failed = !history.loaded
            runHistories[id] = history
        }
    }

    /// A job whose last run, ledger entry or running state changed may have new runs: its loaded history refreshes.
    private func refreshStaleHistories() {
        for (id, history) in runHistories where history.loaded {
            guard let job = job(id: id), Self.signature(job) != history.signature, runLoads.insert(id).inserted else { continue }
            Task { [weak self] in
                await self?.loadRuns(for: id, profile: job.profile)
                self?.runLoads.remove(id)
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
