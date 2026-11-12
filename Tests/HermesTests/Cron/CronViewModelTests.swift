import Foundation
import HermesChat
import HermesCore
import Synchronization
import Testing
@testable import Hermes

@MainActor
struct CronViewModelTests {
    // MARK: Harness

    private struct Harness {
        let model: CronViewModel
        let cron: FakeCron
        let gateway: FakeGateway
        let sleeper: ManualSleeper
    }

    private func makeHarness(_ jobs: [CronJob] = []) -> Harness {
        let cron = FakeCron()
        cron.update { $0.jobs = jobs }
        let gateway = FakeGateway()
        let sleeper = ManualSleeper()
        var configuration = CronViewModel.Configuration()
        configuration.cancelPolls = 3
        let model = CronViewModel(cron: cron, gateway: gateway, configuration: configuration, sleep: sleeper.sleep, now: { testNow })
        return Harness(model: model, cron: cron, gateway: gateway, sleeper: sleeper)
    }

    private func job(
        _ id: String, _ name: String? = nil, state: String = "scheduled", enabled: Bool = true, next: TimeInterval? = 3600
    ) -> CronJob {
        CronJob(
            id: id, name: name ?? "Job \(id)", prompt: "prompt \(id)", schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
            enabled: enabled, state: state, nextRunAt: next.map { testNow.addingTimeInterval($0) }
        )
    }

    private func run(_ id: String, running: Bool = false) -> CronRun {
        CronRun(
            session: SessionSummary(id: id, isActive: running, source: "cron", startedAt: testNow),
            endedAt: running ? nil : testNow.addingTimeInterval(5), endReason: running ? nil : "cron_complete"
        )
    }

    // MARK: Loading

    @Test func firstLoadFillsTheSections() async {
        let h = makeHarness([job("a"), job("b", state: "paused", enabled: false)])
        #expect(h.model.loadState == .idle)
        await h.model.loadIfNeeded()
        #expect(h.model.loadState == .loaded)
        #expect(h.model.sections.map(\.title) == ["Active", "Paused"])
        #expect(h.cron.calls(prefix: "cronJobs").count == 1)
        await h.model.loadIfNeeded()
        #expect(h.cron.calls(prefix: "cronJobs").count == 1, "loaded once")
    }

    @Test func aFailedFirstLoadIsRetriedByRevalidate() async {
        let h = makeHarness([job("a")])
        h.cron.update { $0.jobsError = DashboardError.unreachable("offline") }
        await h.model.loadIfNeeded()
        #expect(h.model.loadState == .failed("Hermes can't be reached."))
        h.cron.update { $0.jobsError = nil }
        await h.model.revalidate()
        #expect(h.model.loadState == .loaded)
        #expect(h.model.jobs.map(\.id) == ["a"])
    }

    @Test func aFailedRefreshKeepsWhatWasLoaded() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        h.cron.update { $0.jobsError = DashboardError.unreachable("offline") }
        await h.model.refresh()
        #expect(h.model.loadState == .loaded)
        #expect(h.model.jobs.map(\.id) == ["a"])
    }

    @Test func revalidateOnlyRefetchesStaleData() async {
        let cron = FakeCron()
        cron.update { $0.jobs = [job("a")] }
        let clock = Mutex(testNow)
        var configuration = CronViewModel.Configuration()
        configuration.staleAfter = 30
        let model = CronViewModel(
            cron: cron, gateway: FakeGateway(), configuration: configuration, sleep: noSleep, now: { clock.withLock { $0 } }
        )
        await model.loadIfNeeded()
        await model.revalidate()
        #expect(cron.calls(prefix: "cronJobs").count == 1, "fresh data is not fetched again")
        clock.withLock { $0 = testNow.addingTimeInterval(31) }
        await model.revalidate()
        #expect(cron.calls(prefix: "cronJobs").count == 2)
    }

    // MARK: Refresh on events and polls

    @Test func cronChangedRefreshesTheListOnceForABurst() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        h.model.start()
        #expect(await eventually { h.gateway.hasEventSubscribers })
        let handled = h.gateway.handledEventCount
        h.cron.update { $0.jobs = [job("a"), job("b")] }
        for _ in 0..<4 { h.gateway.emit(GatewayEvent(sessionID: nil, kind: .cronChanged)) }
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        // The window stays open until `releaseAll`: release it only once the subscriber has handled the whole burst.
        #expect(await eventually { h.gateway.handledEventCount == handled + 4 }, "the burst was not consumed")
        h.sleeper.releaseAll()
        #expect(await eventually { h.model.jobs.count == 2 })
        await drainMainActor()
        #expect(h.sleeper.pendingCount == 0, "the burst opened one window, not one per event")
        #expect(h.cron.calls(prefix: "cronJobs").count == 2, "one refetch for the whole burst")
        h.model.stop()
    }

    @Test func otherEventsDoNotRefresh() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        h.model.start()
        h.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))
        h.gateway.emit(GatewayEvent(sessionID: nil, kind: .cronChanged))
        #expect(await eventually { h.sleeper.pendingCount == 1 }, "the cron event opened a refresh window")
        await drainMainActor()
        #expect(h.sleeper.requestedDurations.count == 1, "the other event opened none")
        h.model.stop()
    }

    @Test func watchPollsEveryThirtySecondsUntilCancelled() async {
        let h = makeHarness([job("a")])
        let task = Task { await h.model.watch() }
        #expect(await eventually { h.cron.calls(prefix: "cronJobs").count == 1 && h.sleeper.pendingCount == 1 })
        #expect(h.sleeper.requestedDurations == [.seconds(30)])
        h.cron.update { $0.jobs = [job("a"), job("b")] }
        h.sleeper.releaseAll()
        #expect(await eventually { h.model.jobs.count == 2 })
        #expect(h.cron.calls(prefix: "cronJobs").count == 2)
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        task.cancel()
        await task.value
        #expect(h.sleeper.pendingCount == 0)
    }

    // MARK: Actions

    @Test func pausingAndResumingShowTheServersAnswer() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        await h.model.togglePause(h.model.jobs[0])
        #expect(h.model.jobs[0].isPaused)
        #expect(h.model.sections.map(\.title) == ["Paused"])
        #expect(h.cron.calls(prefix: "pauseCronJob") == ["pauseCronJob(a)"])
        await h.model.togglePause(h.model.jobs[0])
        #expect(!h.model.jobs[0].isPaused)
        #expect(h.cron.calls(prefix: "resumeCronJob") == ["resumeCronJob(a)"])
    }

    @Test func aFailedPauseToastsTheReason() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        h.cron.update { $0.writeError = DashboardError.notFound }
        await h.model.togglePause(h.model.jobs[0])
        #expect(h.model.toast?.text == "This job no longer exists. It may have been deleted elsewhere.")
        #expect(h.model.toast?.style == .error)
        #expect(!h.model.jobs[0].isPaused)
    }

    @Test func aFetchThatBeganBeforeADeleteCannotResurrectTheJob() async {
        let h = makeHarness([job("a"), job("b")])
        await h.model.loadIfNeeded()
        let gate = AsyncGate()
        h.cron.update { $0.jobsGate = gate }
        let stale = Task { await h.model.refresh() }
        #expect(await eventually { h.cron.calls(prefix: "cronJobs").count == 2 })
        h.model.delete(h.model.jobs[0])
        await h.model.undoWindow.flush()
        gate.open()
        await stale.value
        #expect(h.model.jobs.map(\.id) == ["b"])
    }

    @Test func aFetchThatBeganBeforeAWriteDoesNotUndoIt() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        let gate = AsyncGate()
        h.cron.update { $0.jobsGate = gate }
        let stale = Task { await h.model.refresh() }
        #expect(await eventually { h.cron.calls(prefix: "cronJobs").count == 2 })
        // The stale answer was captured while the job was still active.
        await h.model.togglePause(h.model.jobs[0])
        gate.open()
        await stale.value
        #expect(h.model.jobs[0].isPaused)
        h.cron.update { $0.jobsGate = nil }
        await h.model.refresh()
        #expect(h.model.jobs[0].isPaused, "and the next fetch agrees")
    }

    // MARK: Run now and cancel

    @Test func runNowShowsRunningUntilTheServerAnswersThenRefreshesTheHistory() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        await h.model.loadRuns(for: h.model.jobs[0])
        #expect(h.model.runHistory(for: "a").loaded)
        #expect(h.model.runHistory(for: "a").runs.isEmpty)

        let gate = AsyncGate()
        h.cron.update { $0.triggerGate = gate }
        let task = Task { await h.model.runNow(h.model.jobs[0]) }
        #expect(await eventually { h.model.triggering.contains("a") })
        #expect(h.model.isRunning(h.model.jobs[0]))
        #expect(h.model.jobs[0].lastRunAt == nil)

        // While it runs, the history is polled and the run shows up.
        h.cron.update { $0.runs["a"] = [run("r1", running: true)] }
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        h.sleeper.releaseAll()
        #expect(await eventually { h.model.runHistory(for: "a").runs.map(\.id) == ["r1"] })
        #expect(h.model.runHistory(for: "a").runs[0].isRunning)

        h.cron.update { $0.runs["a"] = [run("r1")] }
        gate.open()
        await task.value
        #expect(!h.model.triggering.contains("a"))
        #expect(!h.model.isRunning(h.model.jobs[0]))
        #expect(h.model.jobs[0].lastStatus == .ok)
        #expect(h.model.runHistory(for: "a").runs.first?.status == .completed)
        #expect(h.sleeper.requestedDurations.contains(.seconds(2)))
    }

    @Test func runNowTwiceStartsOnlyOneRun() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        let gate = AsyncGate()
        h.cron.update { $0.triggerGate = gate }
        let first = Task { await h.model.runNow(h.model.jobs[0]) }
        #expect(await eventually { h.model.triggering.contains("a") })
        await h.model.runNow(h.model.jobs[0])
        gate.open()
        await first.value
        #expect(h.cron.calls(prefix: "triggerCronJob").count == 1)
    }

    @Test func aRunningJobAnswersWithAFriendlyMessage() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        h.cron.update { $0.writeError = DashboardError.conflict("Job is already running or was claimed by another scheduler") }
        await h.model.runNow(h.model.jobs[0])
        #expect(h.model.toast?.text == "This job is already running.")
        #expect(h.model.toast?.style == .info)
        #expect(!h.model.triggering.contains("a"))
    }

    @Test func cancelWithNothingRunningSaysSo() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        let nothing = CronCancelResult(cancelled: false, detail: "No run of this job is in flight — nothing to cancel.")
        h.cron.update { $0.cancelResult = nothing }
        await h.model.cancel(h.model.jobs[0])
        #expect(h.model.toast?.text == "No run of this job is in flight — nothing to cancel.")
        #expect(h.model.toast?.style == .info)
        #expect(h.model.cancelling.isEmpty)
    }

    @Test func cancelFollowsTheJobUntilItHasSettled() async {
        var running = job("a")
        running.liveExecution = CronExecution(id: "e", status: "running")
        let h = makeHarness([running])
        await h.model.loadIfNeeded()
        #expect(h.model.isRunning(h.model.jobs[0]))
        let task = Task { await h.model.cancel(h.model.jobs[0]) }
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        #expect(h.model.cancelling.contains("a"))
        h.sleeper.releaseAll()
        // Still running after the first poll: it waits again.
        #expect(await eventually { h.cron.calls(prefix: "cronJob(a)").count == 1 && h.sleeper.pendingCount == 1 })
        h.cron.update { $0.jobs[0].liveExecution = nil; $0.jobs[0].lastStatusText = "cancelled" }
        h.sleeper.releaseAll()
        await task.value
        #expect(!h.model.isRunning(h.model.jobs[0]))
        #expect(h.model.jobs[0].lastStatus == .cancelled)
        #expect(h.model.cancelling.isEmpty)
        #expect(h.cron.calls(prefix: "cronJob(a)").count == 2)
    }

    @Test func cancelGivesUpPollingAfterTheLimit() async {
        var running = job("a")
        running.liveExecution = CronExecution(id: "e", status: "running")
        let h = makeHarness([running])
        await h.model.loadIfNeeded()
        let task = Task { await h.model.cancel(h.model.jobs[0]) }
        for _ in 0..<3 {
            #expect(await eventually { h.sleeper.pendingCount == 1 })
            h.sleeper.releaseAll()
        }
        await task.value
        #expect(h.cron.calls(prefix: "cronJob(a)").count == 3)
        #expect(h.model.cancelling.isEmpty)
    }

    // MARK: Run history

    @Test func aChangedJobRefreshesItsLoadedHistory() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        await h.model.loadRuns(for: h.model.jobs[0])
        #expect(h.model.runHistory(for: "a").runs.isEmpty)

        h.cron.update { state in
            state.runs["a"] = [run("r1")]
            state.jobs[0].lastRunAt = testNow
            state.jobs[0].lastStatusText = "ok"
        }
        await h.model.refresh()
        #expect(await eventually { h.model.runHistory(for: "a").runs.map(\.id) == ["r1"] })
    }

    @Test func anUnchangedJobKeepsItsHistoryWithoutRefetching() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        await h.model.loadRuns(for: h.model.jobs[0])
        let fetches = h.cron.calls(prefix: "cronRuns").count
        await h.model.refresh()
        await drainMainActor()
        #expect(h.cron.calls(prefix: "cronRuns").count == fetches)
    }

    @Test func aFailedFirstHistoryLoadIsFlagged() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        h.cron.update { $0.runsError = DashboardError.unreachable("offline") }
        await h.model.loadRuns(for: h.model.jobs[0])
        #expect(h.model.runHistory(for: "a").failed)
        #expect(!h.model.runHistory(for: "a").isLoading)
        h.cron.update { $0.runsError = nil; $0.runs["a"] = [run("r1")] }
        await h.model.loadRuns(for: h.model.jobs[0])
        #expect(!h.model.runHistory(for: "a").failed)
        #expect(h.model.runHistory(for: "a").runs.count == 1)
    }

    // MARK: Editor

    private func makeEditor(_ h: Harness, mode: CronEditorModel.Mode) -> CronEditorModel {
        CronEditorModel(
            mode: mode, cron: h.model, agents: [], catalog: ModelCatalog(dashboard: FakeDashboard()),
            filter: .ephemeral()
        )
    }

    @Test func theEditorAsksForAPromptAndASchedule() async {
        let h = makeHarness()
        let editor = makeEditor(h, mode: .create)
        #expect(await editor.save() == nil)
        #expect(editor.promptProblem == "Prompt is required.")
        editor.values.prompt = "Summarize"
        editor.values.schedule = CronScheduleDraft(frequency: .custom, custom: "")
        #expect(editor.promptProblem == nil, "typing clears the problem")
        #expect(await editor.save() == nil)
        #expect(editor.scheduleProblem == "Schedule is required.")
        #expect(h.cron.calls(prefix: "createCronJob").isEmpty, "nothing is sent while the form is incomplete")
    }

    @Test func creatingSendsTheComposedExpressionAndShowsTheJob() async {
        let h = makeHarness()
        let editor = makeEditor(h, mode: .create)
        editor.values.name = "Morning briefing"
        editor.values.prompt = "Summarize"
        editor.values.schedule = CronScheduleDraft(frequency: .weekdays, hour: 8, minute: 30)
        let created = await editor.save()
        #expect(created?.name == "Morning briefing")
        let sent = h.cron.state.withLock { $0.createdBodies }
        #expect(sent.count == 1)
        #expect(sent[0].body["schedule"] == .string("30 8 * * 1-5"))
        #expect(sent[0].body["deliver"] == .string("local"))
        #expect(h.model.jobs.map(\.id) == [created?.id])
    }

    @Test func aBadScheduleShowsUnderTheField() async {
        let h = makeHarness()
        h.cron.update {
            $0.writeError = DashboardError.http(status: 400, detail: "Invalid schedule 'nope'. Use:\n  - Interval: '30m'")
        }
        let editor = makeEditor(h, mode: .create)
        editor.values.prompt = "x"
        editor.values.schedule = CronScheduleDraft(frequency: .custom, custom: "nope")
        #expect(await editor.save() == nil)
        #expect(editor.scheduleProblem == "Invalid schedule 'nope'. Try 0 9 * * *, every 2h or weekdays at 9am.")
        #expect(editor.errorMessage == nil)
        #expect(!editor.isSaving)
        editor.values.schedule.custom = "0 9 * * *"
        #expect(editor.scheduleProblem == nil)
    }

    @Test func otherServerErrorsShowInTheForm() async {
        let h = makeHarness()
        h.cron.update { $0.writeError = DashboardError.http(status: 400, detail: "repeat must be a positive integer") }
        let editor = makeEditor(h, mode: .create)
        editor.values.prompt = "x"
        #expect(await editor.save() == nil)
        #expect(editor.errorMessage == "repeat must be a positive integer")
        #expect(editor.scheduleProblem == nil)
    }

    @Test func editingSendsUpdatesWithANullModelThatClearsThePin() async {
        var pinned = job("a")
        pinned.model = "gpt-5"
        pinned.provider = "openai"
        let h = makeHarness([pinned])
        await h.model.loadIfNeeded()
        let editor = makeEditor(h, mode: .edit(pinned))
        #expect(editor.values.model == ModelSelection(provider: "openai", model: "gpt-5"))
        editor.values.model = nil
        editor.values.name = "Renamed"
        #expect(await editor.save()?.id == "a")
        let sent = h.cron.state.withLock { $0.updates }
        #expect(sent.count == 1)
        #expect(sent[0].updates["model"] == JSONValue.null)
        #expect(sent[0].updates["provider"] == JSONValue.null)
        #expect(sent[0].updates["name"] == .string("Renamed"))
        #expect(h.model.jobs[0].name == "Renamed")
    }

    @Test func aScriptOnlyJobSavesWithoutAPromptOrModel() async {
        let script = CronJob(
            id: "s", name: "Script", prompt: "", schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
            script: "x.sh", noAgent: true
        )
        let h = makeHarness([script])
        await h.model.loadIfNeeded()
        let editor = makeEditor(h, mode: .edit(script))
        #expect(editor.isScriptOnly)
        #expect(await editor.save() != nil)
        let sent = h.cron.state.withLock { $0.updates }
        #expect(sent[0].updates.keys.sorted() == ["deliver", "name", "schedule"])
    }

    @Test func theEditorLoadsDeliveryTargetsAndBlueprintsForANewJob() async {
        let h = makeHarness()
        h.cron.update {
            $0.targets = [.local, CronDeliveryTarget(id: "telegram", name: "Telegram")]
            $0.blueprints = [CronBlueprint(key: "morning-brief", title: "Morning briefing")]
        }
        let editor = makeEditor(h, mode: .create)
        await editor.load()
        #expect(editor.deliverOptions.map(\.id) == ["local", "telegram"])
        #expect(editor.blueprints.map(\.key) == ["morning-brief"])

        let existing = makeEditor(h, mode: .edit(job("a")))
        await existing.load()
        #expect(existing.blueprints.isEmpty, "blueprints only start new jobs")
    }

    @Test func aDeliveryTargetTheHostNoLongerListsStaysSelectable() async {
        var odd = job("a")
        odd.deliver = "slack:#ops"
        let h = makeHarness([odd])
        let editor = makeEditor(h, mode: .edit(odd))
        await editor.load()
        #expect(editor.deliverOptions.map(\.id) == ["local", "slack:#ops"])
    }

    @Test func aBlueprintCreatesTheJobThroughTheServer() async {
        let h = makeHarness()
        let blueprint = CronBlueprint(
            key: "morning-brief", title: "Morning briefing",
            fields: [CronBlueprint.Field(name: "time", kind: .time, label: "What time?", defaultValue: "08:00")]
        )
        h.cron.update { $0.blueprints = [blueprint] }
        let editor = makeEditor(h, mode: .create)
        await editor.load()
        editor.blueprint = blueprint
        #expect(editor.blueprintValues == ["time": "08:00"])
        editor.blueprintValues["time"] = "07:15"
        let created = await editor.save()
        #expect(created != nil, "a blueprint needs no prompt of its own")
        let sent = h.cron.state.withLock { $0.instantiated }
        #expect(sent.count == 1)
        #expect(sent[0].key == "morning-brief")
        #expect(sent[0].values == ["time": "07:15"])
        #expect(h.cron.calls(prefix: "createCronJob").isEmpty)
    }

    @Test func changingTheAgentResetsTheModelAndReloadsTargets() async {
        let h = makeHarness()
        let editor = makeEditor(h, mode: .create)
        editor.values.model = ModelSelection(provider: "openai", model: "gpt-5")
        editor.values.profile = "scout"
        await editor.agentChanged()
        #expect(editor.values.model == nil)
        #expect(h.cron.calls.contains("cronDeliveryTargets(scout)"))
    }
}

// The history after Run Now and Cancel; a separate extension keeps the suite under the type-length limit.
extension CronViewModelTests {
    /// The answer to the trigger changes the job, which used to start a refresh of the history of its own: it took the newer
    /// ticket, so `runNow`'s final load was discarded and `runNow` returned while the history still showed the run as
    /// running (intermittently: whenever that refresh landed after the caller had resumed).
    @Test func runNowEndsWithOneFetchOfTheHistoryAndTheFinalRun() async {
        let h = makeHarness([job("a")])
        await h.model.loadIfNeeded()
        h.cron.update { $0.runs["a"] = [run("r1", running: true)] }
        await h.model.loadRuns(for: h.model.jobs[0])
        #expect(h.model.runHistory(for: "a").runs.first?.status == .running)

        let gate = AsyncGate()
        h.cron.update { $0.triggerGate = gate }
        let task = Task { await h.model.runNow(h.model.jobs[0]) }
        #expect(await eventually { h.model.triggering.contains("a") })
        let fetches = h.cron.calls(prefix: "cronRuns").count
        h.cron.update { $0.runs["a"] = [run("r1")] }
        gate.open()
        await task.value
        #expect(h.cron.calls(prefix: "cronRuns").count == fetches + 1, "the job's answer starts no second fetch")
        #expect(h.model.runHistory(for: "a").runs.first?.status == .completed, "the history is final when runNow returns")
    }

    @Test func cancelEndsWithOneFetchOfTheHistoryAndTheFinalRun() async {
        var running = job("a")
        running.liveExecution = CronExecution(id: "e", status: "running")
        let h = makeHarness([running])
        await h.model.loadIfNeeded()
        h.cron.update { $0.runs["a"] = [run("r1", running: true)] }
        await h.model.loadRuns(for: h.model.jobs[0])
        #expect(h.model.runHistory(for: "a").runs.first?.status == .running)

        let fetches = h.cron.calls(prefix: "cronRuns").count
        let task = Task { await h.model.cancel(h.model.jobs[0]) }
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        h.cron.update { state in
            state.jobs[0].liveExecution = nil
            state.jobs[0].lastStatusText = "cancelled"
            state.runs["a"] = [run("r1")]
        }
        h.sleeper.releaseAll()
        await task.value
        #expect(h.cron.calls(prefix: "cronRuns").count == fetches + 1, "the job's answer starts no second fetch")
        #expect(h.model.runHistory(for: "a").runs.first?.status == .completed, "the history is final when cancel returns")
    }
}
