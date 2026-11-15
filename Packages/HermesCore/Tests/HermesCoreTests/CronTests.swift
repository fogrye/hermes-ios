import Foundation
import Testing
@testable import HermesCore

private struct RunsEnvelope: Decodable {
    var runs: [CronRun]
}

private func close(_ date: Date?, to unix: Double) -> Bool {
    guard let date else { return false }
    return abs(date.timeIntervalSince1970 - unix) < 0.001
}

@Suite("Cron decoding")
struct CronDecodingTests {
    @Test func jobsListFixture() throws {
        let jobs = try Fixture.decode([CronJob].self, from: "cron-jobs")
        #expect(jobs.map(\.displayName) == ["Morning 2", "Interval", "Once", "Script only"])

        let morning = jobs[0]
        #expect(morning.id == "93ebdfc1b53b")
        #expect(morning.prompt == "Say hi")
        #expect(morning.schedule == CronSchedule(kind: "cron", expression: "0 9 * * 1-5", display: "0 9 * * 1-5"))
        #expect(morning.scheduleText == "Weekdays at 9:00")
        #expect(morning.scheduleExpression == "0 9 * * 1-5")
        #expect(morning.enabled)
        #expect(morning.state == "scheduled")
        #expect(morning.phase == .active)
        #expect(morning.deliver == "local")
        #expect(morning.model == nil)
        #expect(morning.profile == nil, "the server's \"default\" profile is the unscoped one")
        #expect(close(morning.nextRunAt, to: 1793952000))
        #expect(morning.lastStatus == .cancelled)
        #expect(morning.latestExecution?.status == "failed")
        #expect(morning.liveExecution == nil)
        #expect(!morning.isRunning)
        #expect(!morning.isScriptOnly)

        #expect(jobs[1].scheduleText == "Every 2 hours")
        #expect(jobs[2].scheduleText == "Every 30 minutes")
        #expect(jobs[1].lastStatus == nil)

        let script = jobs[3]
        #expect(script.isScriptOnly)
        #expect(script.script == "hello.sh")
        #expect(script.prompt.isEmpty)
        #expect(script.lastStatus == .ok)
        #expect(script.displayName == "Script only")
    }

    @Test func displayNameFallsBackToThePromptThenTheScript() {
        #expect(CronJob(id: "a", name: "  ", prompt: "\nSummarize the inbox\nand more").displayName == "Summarize the inbox")
        #expect(CronJob(id: "b", name: nil, prompt: "", script: "backup.sh").displayName == "backup.sh")
        #expect(CronJob(id: "c").displayName == "Untitled job")
    }

    @Test func runningFlagsAndPhases() {
        let live = CronExecution(id: "e", status: "running")
        #expect(CronJob(id: "a", liveExecution: live).isRunning)
        #expect(CronJob(id: "a", liveExecution: live).lastStatus == .running)
        #expect(CronJob(id: "a", state: "running").isRunning)
        #expect(CronJob(id: "a", enabled: false, state: "paused").phase == .paused)
        #expect(CronJob(id: "a", enabled: false).phase == .paused)
        #expect(CronJob(id: "a", state: "completed").phase == .completed)
    }

    @Test func jobWithOnlyAnIdDecodes() throws {
        let job = try JSONDecoder().decode(CronJob.self, from: Data(#"{"id":"x"}"#.utf8))
        #expect(job.enabled)
        #expect(job.state == "scheduled")
        #expect(job.deliver == "local")
        #expect(job.scheduleText == "No schedule")
    }

    @Test func profileOfAnotherAgentIsKept() throws {
        let json = #"{"id":"x","profile":"scout","is_default_profile":false,"catch_up":true,"model":"gpt","provider":"openai"}"#
        let job = try JSONDecoder().decode(CronJob.self, from: Data(json.utf8))
        #expect(job.profile == "scout")
        #expect(job.catchUp == true)
        #expect(job.model == "gpt")
        #expect(job.provider == "openai")
    }

    @Test func agentRunsFixture() throws {
        let runs = try Fixture.decode(RunsEnvelope.self, from: "cron-runs-agent").runs
        let run = try #require(runs.first)
        #expect(run.id.hasPrefix("local-37da5c63"))
        #expect(run.session.source == "cron")
        #expect(run.hasTranscript)
        #expect(run.status == .completed)
        #expect(run.endReason == "cron_complete")
        #expect(run.startedAt == Fixture.date(1793916105.98293))
        #expect(run.endedAt == Fixture.date(1793916110.568704))
        let duration = try #require(run.duration)
        #expect(abs(duration - 4.585774) < 0.001)
        #expect(!run.isRunning)
        #expect(run.title == "Morning 2 · Nov 05 23:01")
        #expect(run.session.profile == nil)
    }

    @Test func scriptOutputRunsHaveNoTranscript() throws {
        let runs = try Fixture.decode(RunsEnvelope.self, from: "cron-runs-script").runs
        let run = try #require(runs.first)
        #expect(run.id.hasPrefix("cron_output:b82627100d83:"))
        #expect(run.session.source == "cron_output")
        #expect(!run.hasTranscript)
        #expect(run.status == .completed)
        #expect(run.title?.hasPrefix("# Cron Job: Script only") == true, "the status prefix is not part of the title")
        #expect(run.output?.contains("hello from script") == true)
        #expect(run.duration == nil)
    }

    @Test func cancelledAndLedgerOnlyRuns() throws {
        let runs = try Fixture.decode(RunsEnvelope.self, from: "cron-runs-ledger").runs
        let failed = try #require(runs.first { $0.id.hasPrefix("cron_output:93ebdfc1b53b:exec") })
        #expect(failed.status == .failed)
        #expect(failed.output == "Fire claim was not acquired")
        #expect(!failed.hasTranscript)

        let cancelled = try #require(runs.first { $0.session.source == "cron" && $0.title?.hasPrefix("cancelled") == true })
        #expect(cancelled.status == .cancelled, "the title's CANCELLED prefix wins over the session's end reason")
        #expect(cancelled.hasTranscript)
    }

    @Test func neverClosedRunsAreRunningOnlyWhileOwned() {
        let summary = SessionSummary(id: "local-1", isActive: false, source: "cron", startedAt: Fixture.date(100))
        #expect(CronRun(session: summary, schedulerOwned: true).status == .running)
        #expect(CronRun(session: summary).status == .unknown)
        var active = summary
        active.isActive = true
        #expect(CronRun(session: active).status == .running)
        #expect(CronRun(session: summary, endedAt: Fixture.date(110), endReason: "cron_incomplete_no_output").status == .failed)
        #expect(CronRun(session: summary, endedAt: Fixture.date(110), endReason: "cron_complete").duration == 10)
    }

    @Test func cancelResults() throws {
        let cancelled = try Fixture.decode(CronCancelResult.self, from: "cron-cancel")
        #expect(cancelled.cancelled)
        #expect(cancelled.executionID != nil)
        let idle = try Fixture.decode(CronCancelResult.self, from: "cron-cancel-idle")
        #expect(!idle.cancelled)
        #expect(idle.detail?.contains("nothing to cancel") == true)
    }

    @Test func deliveryTargets() throws {
        struct Envelope: Decodable { var targets: [CronDeliveryTarget] }
        let targets = try Fixture.decode(Envelope.self, from: "cron-delivery-targets").targets
        #expect(targets.map(\.id) == ["local", "bot-chat:default"])
        #expect(targets[0].name == "Local (save only)")
        #expect(targets.allSatisfy { $0.homeTargetSet })
    }

    @Test func blueprints() throws {
        struct Envelope: Decodable { var blueprints: [CronBlueprint] }
        let blueprints = try Fixture.decode(Envelope.self, from: "cron-blueprints").blueprints
        #expect(blueprints.map(\.key) == ["morning-brief", "important-mail", "custom-reminder"])
        let morning = blueprints[0]
        #expect(morning.title == "Morning briefing")
        #expect(morning.fields.map(\.kind) == [.time, .enum])
        #expect(morning.defaultValues == ["time": "08:00", "deliver": "origin"])
        #expect(morning.fields[1].options == ["origin", "local", "bot-chat:default"])
        #expect(blueprints[1].defaultValues["interval_min"] == "30")
        #expect(blueprints[2].fields.map(\.kind) == [.text, .time, .weekdays, .enum])
    }
}

@Suite("Cron dates")
struct CronDateTests {
    @Test func parsesServerTimestamps() {
        #expect(close(CronDate.parse("2026-11-06T09:00:00+01:00"), to: 1793952000))
        #expect(close(CronDate.parse("2026-11-05T23:01:17.262338+01:00"), to: 1793916077.262))
        #expect(close(CronDate.parse("2026-11-06T08:00:00Z"), to: 1793952000))
        #expect(close(CronDate.parse("2026-11-06T09:00:00+0100"), to: 1793952000))
        #expect(close(CronDate.parse("2026-11-06T08:00:00.5Z"), to: 1793952000.5))
    }

    @Test func naiveTimestampsAreLocalTime() {
        let utc = TimeZone(identifier: "UTC")!
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        #expect(close(CronDate.parse("2026-11-06T09:00:00", timeZone: utc), to: 1793955600))
        #expect(close(CronDate.parse("2026-11-06T09:00:00", timeZone: berlin), to: 1793952000))
        #expect(close(CronDate.parse("2026-11-06 09:00:00", timeZone: berlin), to: 1793952000))
    }

    @Test func rejectsGarbage() {
        #expect(CronDate.parse("") == nil)
        #expect(CronDate.parse("tomorrow") == nil)
    }

    @Test func unixSecondsDecode() throws {
        let job = try JSONDecoder().decode(CronJob.self, from: Data(#"{"id":"x","next_run_at":1793952000.5,"last_run_at":""}"#.utf8))
        #expect(job.nextRunAt == Fixture.date(1793952000.5))
        #expect(job.lastRunAt == nil)
    }
}

@Suite("Cron schedule presets")
struct CronSchedulePresetTests {
    @Test(arguments: [
        (CronFrequency.daily, "30 7 * * *"),
        (CronFrequency.weekdays, "30 7 * * 1-5"),
        (CronFrequency.weekly, "30 7 * * 1"),
        (CronFrequency.monthly, "30 7 1 * *"),
        (CronFrequency.hourly, "0 * * * *"),
        (CronFrequency.every15Minutes, "*/15 * * * *"),
    ])
    func compositionAndRoundTrip(frequency: CronFrequency, expression: String) {
        let draft = CronScheduleDraft(frequency: frequency, hour: 7, minute: 30)
        #expect(draft.expression == expression)
        let parsed = CronScheduleDraft(expression: expression)
        #expect(parsed.frequency == frequency)
        if frequency.usesTime {
            #expect(parsed.hour == 7)
            #expect(parsed.minute == 30)
        }
    }

    @Test func defaultsMatchDesktop() {
        #expect(CronScheduleDraft().expression == "0 9 * * *")
        #expect(CronScheduleDraft(frequency: .weekdays).expression == "0 9 * * 1-5")
        #expect(CronScheduleDraft(frequency: .weekly).expression == "0 9 * * 1")
        #expect(CronScheduleDraft(frequency: .monthly).expression == "0 9 1 * *")
    }

    @Test func customKeepsTheTypedText() {
        #expect(CronScheduleDraft(frequency: .custom, custom: "  weekdays at 9am ").expression == "weekdays at 9am")
        let unknown = CronScheduleDraft(expression: "0 9,17 * * *")
        #expect(unknown.frequency == .custom)
        #expect(unknown.custom == "0 9,17 * * *")
        #expect(CronScheduleDraft(expression: "every 120m").frequency == .custom)
        #expect(CronScheduleDraft(frequency: .custom, custom: "  ").expression.isEmpty)
    }

    @Test func humanizesPresets() {
        #expect(CronSchedulePreset.humanized("0 9 * * *") == "Daily at 9:00")
        #expect(CronSchedulePreset.humanized("5 14 * * *") == "Daily at 14:05")
        #expect(CronSchedulePreset.humanized("0 9 * * 1-5") == "Weekdays at 9:00")
        #expect(CronSchedulePreset.humanized("0 9 * * 1") == "Weekly on Monday at 9:00")
        #expect(CronSchedulePreset.humanized("0 18 * * 0") == "Weekly on Sunday at 18:00")
        #expect(CronSchedulePreset.humanized("0 18 * * 7") == "Weekly on Sunday at 18:00")
        #expect(CronSchedulePreset.humanized("0 9 1 * *") == "Monthly on the 1st at 9:00")
        #expect(CronSchedulePreset.humanized("0 * * * *") == "Hourly")
        #expect(CronSchedulePreset.humanized("*/15 * * * *") == "Every 15 minutes")
        #expect(CronSchedulePreset.humanized("*/1 * * * *") == "Every minute")
        #expect(CronSchedulePreset.humanized("20 * * * *") == "Every hour at :20")
    }

    @Test func humanizesStepsAndRanges() {
        #expect(CronSchedulePreset.humanized("0 */6 * * *") == "Every 6 hours")
        #expect(CronSchedulePreset.humanized("0 */2 * * *") == "Every 2 hours")
        #expect(CronSchedulePreset.humanized("0 */1 * * *") == "Every hour")
        #expect(CronSchedulePreset.humanized("30 */4 * * *") == "Every 4 hours at :30")
        #expect(CronSchedulePreset.humanized("5 */12 * * *") == "Every 12 hours at :05")
        #expect(CronSchedulePreset.humanized("0 9 * * 0,6") == "Weekends at 9:00")
        #expect(CronSchedulePreset.humanized("30 10 * * 6,7") == "Weekends at 10:30")
        #expect(CronSchedulePreset.humanized("0 9 * * 1-3") == "Monday to Wednesday at 9:00")
        #expect(CronSchedulePreset.humanized("0 9 * * 5-7") == "Friday to Sunday at 9:00")
        #expect(CronSchedulePreset.humanized("0 9 * * 0-6") == "Daily at 9:00")
        #expect(CronSchedulePreset.humanized("0 9 * * 1,3,5") == "Weekly on Monday, Wednesday and Friday at 9:00")
        #expect(CronSchedulePreset.humanized("0 9 * * 5,1") == "Weekly on Monday and Friday at 9:00")
    }

    @Test func leavesTheRestAlone() {
        #expect(CronSchedulePreset.humanized("0 9,17 * * *") == nil)
        #expect(CronSchedulePreset.humanized("0 9 15 * *") == nil)
        #expect(CronSchedulePreset.humanized("every 2h") == nil)
        #expect(CronSchedulePreset.humanized("61 9 * * *") == nil)
        #expect(CronSchedulePreset.humanized("0 25 * * *") == nil)
        let odd = CronJob(
            id: "a", schedule: CronSchedule(kind: "cron", expression: "0 9,17 * * *", display: "0 9,17 * * *"),
            scheduleDisplay: "0 9,17 * * *"
        )
        #expect(odd.scheduleText == "0 9,17 * * *")
        #expect(CronSchedulePreset.humanized("0 */5 * * *") == nil, "5 does not divide the day: it is not every 5 hours")
        #expect(CronSchedulePreset.humanized("0 */24 * * *") == nil)
        #expect(CronSchedulePreset.humanized("0 */0 * * *") == nil)
        #expect(CronSchedulePreset.humanized("0 9-17 * * *") == nil)
        #expect(CronSchedulePreset.humanized("0 */6 * * 1") == nil)
        #expect(CronSchedulePreset.humanized("0 9 * * 1,1") == nil)
        #expect(CronSchedulePreset.humanized("0 9 * * 3-1") == nil)
        #expect(CronSchedulePreset.humanized("0 9 * * 1,8") == nil)
    }

    @Test func humanizesIntervals() {
        #expect(CronSchedulePreset.humanizedInterval(minutes: 1) == "Every minute")
        #expect(CronSchedulePreset.humanizedInterval(minutes: 45) == "Every 45 minutes")
        #expect(CronSchedulePreset.humanizedInterval(minutes: 60) == "Every hour")
        #expect(CronSchedulePreset.humanizedInterval(minutes: 120) == "Every 2 hours")
        #expect(CronSchedulePreset.humanizedInterval(minutes: 90) == "Every 90 minutes")
        #expect(CronSchedulePreset.humanizedInterval(minutes: 1440) == "Every day")
        #expect(CronSchedulePreset.humanizedInterval(minutes: 2880) == "Every 2 days")
    }
}

@Suite("Cron timing")
struct CronTimingTests {
    private let now = Fixture.date(1793872800)  // 2026-11-05 10:00 UTC

    @Test func nextRunOfAJob() {
        func job(next: TimeInterval?, enabled: Bool = true, state: String = "scheduled", live: Bool = false) -> CronJob {
            CronJob(
                id: "a", enabled: enabled, state: state, nextRunAt: next.map { now.addingTimeInterval($0) },
                liveExecution: live ? CronExecution(id: "e", status: "running") : nil
            )
        }
        #expect(CronTiming.nextRun(for: job(next: 7300), now: now) == .upcoming(now.addingTimeInterval(7300)))
        let late = CronTiming.nextRun(for: job(next: -30), now: now)
        #expect(late == .upcoming(now.addingTimeInterval(-30)), "a tick of lateness is not overdue")
        #expect(CronTiming.nextRun(for: job(next: -3600), now: now) == .overdue(since: now.addingTimeInterval(-3600)))
        #expect(CronTiming.nextRun(for: job(next: -3600, live: true), now: now) == .running)
        #expect(CronTiming.nextRun(for: job(next: 3600, enabled: false, state: "paused"), now: now) == nil)
        #expect(CronTiming.nextRun(for: job(next: nil), now: now) == nil)
    }
}

@Suite("Cron editor payloads")
struct CronEditorTests {
    private let agentJob = CronJob(
        id: "j", name: "Brief", prompt: "Hi", schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
        deliver: "local", model: "gpt-5", provider: "openai"
    )

    @Test func validation() {
        #expect(CronEditorValues().problem() == .promptRequired)
        #expect(CronEditorValues(prompt: "  \n ").problem() == .promptRequired)
        #expect(CronEditorValues(prompt: "x", schedule: CronScheduleDraft(frequency: .custom, custom: " ")).problem() == .scheduleRequired)
        #expect(CronEditorValues(prompt: "x").problem() == nil)
        #expect(CronEditorValues().problem(scriptOnly: true) == nil, "a script-only job needs no prompt")
        #expect(CronEditorValues.Problem.promptRequired.message == "Prompt is required.")
        #expect(CronEditorValues.Problem.scheduleRequired.message == "Schedule is required.")
    }

    @Test func createBodyIsMinimal() {
        let values = CronEditorValues(
            prompt: "  Summarize  ", schedule: CronScheduleDraft(frequency: .weekdays, hour: 8, minute: 15)
        )
        #expect(values.createBody() == [
            "prompt": .string("Summarize"),
            "schedule": .string("15 8 * * 1-5"),
            "deliver": .string("local"),
        ])
    }

    @Test func createBodyCarriesNameModelAndCatchUp() {
        let values = CronEditorValues(
            name: " Morning briefing ", prompt: "p", schedule: CronScheduleDraft(frequency: .custom, custom: "every 2h"),
            deliver: "bot-chat:default", model: ModelSelection(provider: "openai", model: "gpt-5"), catchUp: false
        )
        #expect(values.createBody() == [
            "prompt": .string("p"), "schedule": .string("every 2h"), "deliver": .string("bot-chat:default"),
            "name": .string("Morning briefing"), "model": .string("gpt-5"), "provider": .string("openai"), "catch_up": .bool(false),
        ])
    }

    @Test func updateAlwaysSendsDeliverNameScheduleAndPrompt() {
        var values = CronEditorValues(job: agentJob)
        values.name = "  Renamed "
        values.prompt = " New prompt "
        values.schedule = CronScheduleDraft(frequency: .daily, hour: 7, minute: 5)
        let updates = values.updates(for: agentJob)
        #expect(updates["name"] == .string("Renamed"))
        #expect(updates["prompt"] == .string("New prompt"))
        #expect(updates["schedule"] == .string("5 7 * * *"))
        #expect(updates["deliver"] == .string("local"))
        #expect(updates["model"] == .string("gpt-5"))
        #expect(updates["provider"] == .string("openai"))
        #expect(updates["catch_up"] == nil, "catch-up goes out only when it changed")
    }

    @Test func clearingTheModelSendsNull() {
        var values = CronEditorValues(job: agentJob)
        values.model = nil
        let updates = values.updates(for: agentJob)
        #expect(updates["model"] == JSONValue.null)
        #expect(updates["provider"] == JSONValue.null)
        #expect(updates.keys.contains("model"), "null is sent, not omitted: it clears the pin")
    }

    @Test func aJobWithoutAModelSendsNullToo() {
        let job = CronJob(id: "j", name: "n", prompt: "p")
        let updates = CronEditorValues(job: job).updates(for: job)
        #expect(updates["model"] == JSONValue.null)
        #expect(updates["provider"] == JSONValue.null)
    }

    @Test func scriptOnlyJobsOmitModelProviderAndAnEmptyPrompt() {
        let job = CronJob(id: "s", name: "Script", prompt: "", script: "x.sh", noAgent: true)
        let updates = CronEditorValues(job: job).updates(for: job)
        #expect(updates.keys.sorted() == ["deliver", "name", "schedule"])

        var withPrompt = CronEditorValues(job: job)
        withPrompt.prompt = "note"
        #expect(withPrompt.updates(for: job)["prompt"] == .string("note"))
    }

    @Test func catchUpIsSentWhenChanged() {
        var values = CronEditorValues(job: agentJob)
        values.catchUp = true
        #expect(values.updates(for: agentJob)["catch_up"] == .bool(true))

        let pinned = CronJob(id: "j", name: "n", prompt: "p", catchUp: true)
        var back = CronEditorValues(job: pinned)
        #expect(back.updates(for: pinned)["catch_up"] == nil)
        back.catchUp = nil
        #expect(back.updates(for: pinned)["catch_up"] == JSONValue.null)
    }

    @Test func editorStartsFromTheJob() {
        let job = CronJob(
            id: "j", name: "Brief", prompt: "Hi", schedule: CronSchedule(kind: "cron", expression: "30 7 * * 1-5"),
            deliver: "bot-chat:default", model: "gpt-5", provider: "openai", catchUp: true, profile: "scout"
        )
        let values = CronEditorValues(job: job)
        #expect(values.profile == "scout")
        #expect(values.schedule == CronScheduleDraft(frequency: .weekdays, hour: 7, minute: 30))
        #expect(values.model == ModelSelection(provider: "openai", model: "gpt-5"))
        #expect(values.deliver == "bot-chat:default")
        #expect(values.catchUp == true)
    }
}

@Suite("Cron errors")
struct CronFailureTests {
    @Test func badScheduleBelongsUnderTheField() throws {
        let data = try Fixture.data("cron-error-bad-schedule")
        let detail = try #require(JSONDecoder().decode(JSONValue.self, from: data)["detail"]?.stringValue)
        let failure = CronFailure.from(DashboardError.http(status: 400, detail: detail))
        #expect(failure == .schedule("Invalid schedule 'not a schedule'"), "the server's multi-line help is dropped")
    }

    @Test func otherMappings() {
        let positive = DashboardError.http(status: 400, detail: "repeat must be a positive integer")
        #expect(CronFailure.from(positive) == .rejected(detail: "repeat must be a positive integer"))
        #expect(CronFailure.from(DashboardError.conflict("Job is already running")) == .alreadyRunning)
        #expect(CronFailure.from(DashboardError.notFound) == .gone)
        #expect(CronFailure.from(DashboardError.http(status: 400, detail: nil)) == .rejected(detail: nil))
        #expect(CronFailure.from(DashboardError.http(status: 503, detail: nil)) == .storeNotReady)
        #expect(CronFailure.from(DashboardError.http(status: 500, detail: nil)) == .unknown)
        #expect(CronFailure.from(DashboardError.unreachable("offline")) == .unreachable(reason: "offline"))
        #expect(CronFailure.from(AuthError.sessionExpired) == .sessionExpired)
        #expect(CronFailure.from(CronFailure.gone) == .gone)
    }
}

@Suite("Cron list")
struct CronListTests {
    private func job(
        _ id: String,
        _ name: String,
        next: TimeInterval? = nil,
        last: TimeInterval? = nil,
        enabled: Bool = true,
        state: String = "scheduled"
    ) -> CronJob {
        CronJob(
            id: id, name: name, prompt: "p \(id)", enabled: enabled, state: state,
            nextRunAt: next.map { Date(timeIntervalSince1970: $0) }, lastRunAt: last.map { Date(timeIntervalSince1970: $0) }
        )
    }

    @Test func sectionsByPhaseAndOrder() {
        let jobs = [
            job("a", "Zeta", next: 300), job("b", "Alpha", next: 100), job("c", "Beta"),
            job("d", "Paused B", next: 50, enabled: false, state: "paused"), job("e", "Paused A", enabled: false, state: "paused"),
            job("f", "Done old", last: 10, state: "completed"), job("g", "Done new", last: 90, state: "completed"),
        ]
        let sections = CronJobList.sections(jobs)
        #expect(sections.map(\.title) == ["Active", "Paused", "Completed"])
        #expect(sections[0].jobs.map(\.id) == ["b", "a", "c"], "soonest first, never-scheduled last")
        #expect(sections[1].jobs.map(\.id) == ["e", "d"], "paused by name")
        #expect(sections[2].jobs.map(\.id) == ["g", "f"], "completed, newest last run first")
    }

    @Test func emptySectionsAreLeftOut() {
        #expect(CronJobList.sections([]).isEmpty)
        #expect(CronJobList.sections([job("a", "A")]).map(\.title) == ["Active"])
    }
}

@Suite("Cron run reconciliation")
struct CronRunReconcileTests {
    private func run(_ id: String, at start: Double, execution: String? = nil) -> CronRun {
        let summary = SessionSummary(id: id, isActive: false, source: "cron", startedAt: Date(timeIntervalSince1970: start))
        let ended = Date(timeIntervalSince1970: start + 2)
        return CronRun(session: summary, endedAt: ended, endReason: "cron_complete", executionID: execution)
    }

    private func job(_ status: String, lastRun: Double, execution: String? = nil) -> CronJob {
        CronJob(
            id: "j", lastRunAt: Date(timeIntervalSince1970: lastRun), lastStatusText: status,
            latestExecution: execution.map { CronExecution(id: $0, status: "failed") }
        )
    }

    @Test func reconciles() {
        let failed = job("error", lastRun: 1000, execution: "e2")
        #expect(run("a", at: 1000, execution: "e2").reconciled(with: failed).status == .failed)
        #expect(run("b", at: 1030).reconciled(with: job("error", lastRun: 1000)).status == .failed)
        #expect(run("c", at: 400, execution: "e1").reconciled(with: failed).status == .completed)
        let ok = job("ok", lastRun: 1000, execution: "e2")
        #expect(run("d", at: 1000, execution: "e2").reconciled(with: ok).status == .completed)
    }
}
