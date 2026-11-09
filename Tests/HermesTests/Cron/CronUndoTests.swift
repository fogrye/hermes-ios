import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// Deleting a scheduled job: the row goes at once, "Job deleted · Undo" offers it back, and the server hears of it only
/// when the undo window settles.
@MainActor
struct CronUndoTests {
    private struct Harness {
        let model: CronViewModel
        let cron: FakeCron
        let sleeper: ManualSleeper
    }

    private func makeHarness(_ jobs: [CronJob]) -> Harness {
        let cron = FakeCron()
        cron.update { $0.jobs = jobs }
        let sleeper = ManualSleeper()
        let model = CronViewModel(cron: cron, gateway: FakeGateway(), sleep: sleeper.sleep, now: { testNow })
        return Harness(model: model, cron: cron, sleeper: sleeper)
    }

    private func job(_ id: String) -> CronJob {
        CronJob(
            id: id, name: "Job \(id)", prompt: "prompt \(id)", schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
            enabled: true, state: "scheduled", nextRunAt: testNow.addingTimeInterval(3600)
        )
    }

    private func run(_ id: String) -> CronRun {
        CronRun(
            session: SessionSummary(id: id, isActive: false, source: "cron", startedAt: testNow),
            endedAt: testNow.addingTimeInterval(5), endReason: "cron_complete"
        )
    }

    @Test func deleteRemovesTheRowAtOnceAndSendsItOnlyWhenTheWindowEnds() async {
        let h = makeHarness([job("a"), job("b")])
        await h.model.loadIfNeeded()
        h.model.delete(h.model.jobs[0])
        #expect(h.model.jobs.map(\.id) == ["b"])
        #expect(h.model.undoWindow.notice?.message == "Job deleted")
        #expect(h.cron.calls(prefix: "deleteCronJob").isEmpty, "nothing is sent while the undo window is open")

        #expect(await eventually { h.sleeper.pendingCount == 1 })
        h.sleeper.releaseAll()
        #expect(await eventually { h.cron.calls(prefix: "deleteCronJob") == ["deleteCronJob(a)"] })
        #expect(h.model.jobs.map(\.id) == ["b"])
        #expect(h.model.undoWindow.notice == nil)
    }

    @Test func undoPutsTheJobBackInPlaceWithItsHistoryAndNothingIsSent() async {
        let h = makeHarness([job("a"), job("b")])
        h.cron.update { $0.runs["a"] = [run("r1")] }
        await h.model.loadIfNeeded()
        await h.model.loadRuns(for: h.model.jobs[0])
        #expect(h.model.runHistory(for: "a").runs.map(\.id) == ["r1"])

        h.model.delete(h.model.jobs[0])
        #expect(h.model.runHistory(for: "a").runs.isEmpty)
        h.model.undoWindow.undo()

        #expect(h.model.jobs.map(\.id) == ["a", "b"])
        #expect(h.model.runHistory(for: "a").runs.map(\.id) == ["r1"])
        await h.model.undoWindow.flush()
        #expect(h.cron.calls(prefix: "deleteCronJob").isEmpty)
        await h.model.refresh()
        #expect(h.model.jobs.map(\.id) == ["a", "b"], "an undone delete is not remembered as a deletion")
    }

    @Test func backgroundingTheAppSendsTheOpenDeleteAtOnce() async {
        let h = makeHarness([job("a"), job("b")])
        await h.model.loadIfNeeded()
        h.model.delete(h.model.jobs[1])
        await h.model.undoWindow.flush()
        #expect(h.cron.calls(prefix: "deleteCronJob") == ["deleteCronJob(b)"])
        #expect(h.model.undoWindow.notice == nil)
    }

    @Test func aRefusedDeleteRestoresTheJobWhereItWasAndToastsTheReason() async {
        let h = makeHarness([job("a"), job("b")])
        await h.model.loadIfNeeded()
        h.cron.update { $0.writeError = DashboardError.http(status: 500, detail: nil) }
        h.model.delete(h.model.jobs[0])
        #expect(h.model.jobs.map(\.id) == ["b"])
        await h.model.undoWindow.flush()
        #expect(h.model.jobs.map(\.id) == ["a", "b"], "the job is back where it was")
        #expect(h.model.toast?.style == .error)
        await h.model.refresh()
        #expect(h.model.jobs.map(\.id) == ["a", "b"], "and a later fetch keeps it")
    }

    @Test func aJobPageThatClosesLetsTheRowGoOnceTheListIsInView() async {
        let h = makeHarness([job("a"), job("b")])
        await h.model.loadIfNeeded()
        h.model.delete(closing: h.model.jobs[0])
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        #expect(h.model.jobs.map(\.id) == ["a", "b"], "the row is still there while the page closes")
        #expect(h.model.undoWindow.notice == nil)

        h.sleeper.releaseAll()
        #expect(await eventually { h.model.undoWindow.notice?.message == "Job deleted" })
        #expect(h.model.jobs.map(\.id) == ["b"])
        await h.model.undoWindow.flush()
    }
}
