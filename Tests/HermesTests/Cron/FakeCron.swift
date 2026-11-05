import Foundation
import HermesCore
import Synchronization

/// Scriptable `CronServicing`. Every call is recorded in `calls`; the job store behaves like the server's (pause, resume,
/// delete, create and update change it; `cronJobs` returns it).
final class FakeCron: CronServicing {
    struct State {
        var calls: [String] = []
        var jobs: [CronJob] = []
        var jobsError: (any Error)?
        /// Held (after `cronJobs` captured its answer) until the gate opens.
        var jobsGate: AsyncGate?
        var runs: [String: [CronRun]] = [:]
        var runsError: (any Error)?
        /// Fails every write (pause, resume, delete, create, update, trigger, cancel).
        var writeError: (any Error)?
        /// Held (after `triggerCronJob` was recorded) until the gate opens; the run "happens" meanwhile.
        var triggerGate: AsyncGate?
        var cancelResult = CronCancelResult(cancelled: true)
        var createdBodies: [(body: [String: JSONValue], profile: String?)] = []
        var updates: [(id: String, updates: [String: JSONValue], profile: String?)] = []
        var targets: [CronDeliveryTarget] = [.local]
        var blueprints: [CronBlueprint] = []
        var instantiated: [(key: String, values: [String: String], profile: String?)] = []
        var nextID = 1
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func calls(prefix: String) -> [String] { calls.filter { $0.hasPrefix(prefix) } }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    private func record(_ call: String) {
        state.withLock { $0.calls.append(call) }
    }

    private func writeFailure() throws {
        if let error = state.withLock({ $0.writeError }) { throw error }
    }

    private func modify(_ id: String, _ change: (inout CronJob) -> Void) throws -> CronJob {
        try state.withLock { state in
            guard let index = state.jobs.firstIndex(where: { $0.id == id }) else { throw DashboardError.notFound }
            change(&state.jobs[index])
            return state.jobs[index]
        }
    }

    func cronJobs() async throws -> [CronJob] {
        record("cronJobs")
        let (jobs, error, gate) = state.withLock { ($0.jobs, $0.jobsError, $0.jobsGate) }
        await gate?.wait()
        if let error { throw error }
        return jobs
    }

    func cronJob(id: String, profile: String?) async throws -> CronJob {
        record("cronJob(\(id))")
        return try state.withLock { state in
            guard let job = state.jobs.first(where: { $0.id == id }) else { throw DashboardError.notFound }
            return job
        }
    }

    func cronRuns(jobID: String, profile: String?, limit: Int) async throws -> [CronRun] {
        record("cronRuns(\(jobID))")
        if let error = state.withLock({ $0.runsError }) { throw error }
        return state.withLock { $0.runs[jobID] ?? [] }
    }

    func createCronJob(body: [String: JSONValue], profile: String?) async throws -> CronJob {
        record("createCronJob")
        try writeFailure()
        return state.withLock { state in
            state.createdBodies.append((body, profile))
            let job = CronJob(
                id: "new-\(state.nextID)", name: body["name"]?.stringValue, prompt: body["prompt"]?.stringValue ?? "",
                schedule: CronSchedule(kind: "cron", expression: body["schedule"]?.stringValue),
                deliver: body["deliver"]?.stringValue ?? "local", profile: profile
            )
            state.nextID += 1
            state.jobs.append(job)
            return job
        }
    }

    func updateCronJob(id: String, updates: [String: JSONValue], profile: String?) async throws -> CronJob {
        record("updateCronJob(\(id))")
        try writeFailure()
        state.withLock { $0.updates.append((id, updates, profile)) }
        return try modify(id) { job in
            if let name = updates["name"]?.stringValue { job.name = name }
            if let prompt = updates["prompt"]?.stringValue { job.prompt = prompt }
            if let schedule = updates["schedule"]?.stringValue { job.schedule = CronSchedule(kind: "cron", expression: schedule) }
        }
    }

    func pauseCronJob(id: String, profile: String?) async throws -> CronJob {
        record("pauseCronJob(\(id))")
        try writeFailure()
        return try modify(id) { $0.enabled = false; $0.state = "paused" }
    }

    func resumeCronJob(id: String, profile: String?) async throws -> CronJob {
        record("resumeCronJob(\(id))")
        try writeFailure()
        return try modify(id) { $0.enabled = true; $0.state = "scheduled" }
    }

    func triggerCronJob(id: String, profile: String?) async throws -> CronJob {
        record("triggerCronJob(\(id))")
        try writeFailure()
        await state.withLock { $0.triggerGate }?.wait()
        return try modify(id) { job in
            job.lastRunAt = Date(timeIntervalSince1970: 1_800_000_100)
            job.lastStatusText = "ok"
            job.latestExecution = CronExecution(id: "exec-\(job.lastRunAt?.timeIntervalSince1970 ?? 0)", status: "completed")
        }
    }

    func cancelCronRun(id: String, profile: String?) async throws -> CronCancelResult {
        record("cancelCronRun(\(id))")
        try writeFailure()
        return state.withLock { $0.cancelResult }
    }

    func deleteCronJob(id: String, profile: String?) async throws {
        record("deleteCronJob(\(id))")
        try writeFailure()
        state.withLock { state in state.jobs.removeAll { $0.id == id } }
    }

    func cronDeliveryTargets(profile: String?) async throws -> [CronDeliveryTarget] {
        record("cronDeliveryTargets(\(profile ?? "-"))")
        return state.withLock { $0.targets }
    }

    func cronBlueprints(profile: String?) async throws -> [CronBlueprint] {
        record("cronBlueprints(\(profile ?? "-"))")
        return state.withLock { $0.blueprints }
    }

    func instantiateCronBlueprint(key: String, values: [String: String], profile: String?) async throws -> CronJob {
        record("instantiateCronBlueprint(\(key))")
        try writeFailure()
        return state.withLock { state in
            state.instantiated.append((key, values, profile))
            let job = CronJob(id: "bp-\(state.nextID)", name: key, prompt: "from \(key)", profile: profile)
            state.nextID += 1
            state.jobs.append(job)
            return job
        }
    }
}
