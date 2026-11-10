import Foundation
import Testing
@testable import Hermes

/// The deferred-delete state machine: a change is applied on screen at once, and the server hears of it only when the
/// window settles (it ends, another change is offered, or the app / screen asks for a flush).
@MainActor
struct UndoWindowTests {
    @MainActor final class Log {
        var events: [String] = []
    }

    private func makeWindow() -> (window: UndoWindow, sleeper: ManualSleeper, log: Log) {
        let sleeper = ManualSleeper()
        return (UndoWindow(duration: .seconds(5), sleep: sleeper.sleep), sleeper, Log())
    }

    private func offer(_ window: UndoWindow, _ name: String, log: Log, gate: AsyncGate? = nil) {
        window.offer(
            "\(name) deleted",
            undo: { log.events.append("undo \(name)") },
            commit: {
                await gate?.wait()
                log.events.append("commit \(name)")
            }
        )
    }

    @Test func aChangeStaysOpenForTheWindowAndSendsNothing() async {
        let (window, sleeper, log) = makeWindow()
        offer(window, "a", log: log)

        #expect(window.isOpen)
        #expect(window.notice?.message == "a deleted")
        #expect(await eventually { sleeper.requestedDurations == [.seconds(5)] })
        await drainMainActor()
        #expect(log.events.isEmpty)
    }

    @Test func undoRunsTheUndoOnlyAndNeverTheCommit() async {
        let (window, sleeper, log) = makeWindow()
        offer(window, "a", log: log)
        #expect(await eventually { sleeper.pendingCount == 1 })

        window.undo()
        #expect(log.events == ["undo a"])
        #expect(window.notice == nil)
        #expect(!window.isOpen)
        #expect(await eventually { sleeper.pendingCount == 0 }, "the timer is gone with the change")

        sleeper.releaseAll()
        await window.flush()
        #expect(log.events == ["undo a"], "a taken-back change is never sent")
        window.undo()
        #expect(log.events == ["undo a"], "a second Undo does nothing")
    }

    @Test func theWindowEndingSendsTheChangeOnce() async {
        let (window, sleeper, log) = makeWindow()
        offer(window, "a", log: log)
        #expect(await eventually { sleeper.pendingCount == 1 })

        sleeper.releaseAll()
        #expect(await eventually { log.events == ["commit a"] })
        #expect(window.notice == nil)
        #expect(!window.isOpen)

        window.undo()
        await window.flush()
        #expect(log.events == ["commit a"], "too late to undo, and nothing is sent twice")
    }

    @Test func aNewChangeSettlesTheOpenOneAtOnce() async {
        let (window, _, log) = makeWindow()
        offer(window, "a", log: log)
        offer(window, "b", log: log)

        #expect(window.notice?.message == "b deleted", "the toast is the newest change")
        await window.flush()
        #expect(log.events == ["commit a", "commit b"], "the first was sent when the second came, the second by the flush")
    }

    @Test func undoTakesBackTheNewestChangeOnly() async {
        let (window, _, log) = makeWindow()
        offer(window, "c", log: log)
        offer(window, "d", log: log)

        window.undo()
        await window.flush()
        #expect(log.events.contains("undo d"))
        #expect(log.events.contains("commit c"))
        #expect(!log.events.contains("commit d"))
    }

    @Test func aStaleUndoIsIgnored() async {
        let (window, _, log) = makeWindow()
        offer(window, "a", log: log)
        let stale = window.notice?.id
        offer(window, "b", log: log)

        window.undo(stale)
        #expect(window.isOpen, "the toast of the first change cannot take back the second")
        #expect(!log.events.contains("undo a"))
        #expect(!log.events.contains("undo b"))
        await window.flush()
    }

    @Test func flushSendsTheOpenChangeAndWaitsForTheRequest() async {
        let (window, _, log) = makeWindow()
        let gate = AsyncGate()
        offer(window, "a", log: log, gate: gate)

        var finished = false
        let flush = Task {
            await window.flush()
            finished = true
        }
        #expect(await eventually { gate.waiterCount == 1 })
        #expect(window.notice == nil, "the toast goes as soon as the change is final")
        #expect(!finished, "the flush returns only when the request has been answered")

        gate.open()
        await flush.value
        #expect(finished)
        #expect(log.events == ["commit a"])
    }

    @Test func flushWithNothingOpenDoesNothing() async {
        let (window, _, log) = makeWindow()
        await window.flush()
        #expect(log.events.isEmpty)
        #expect(window.notice == nil)
    }

    @Test func aSettledChangeStillBeingSentCountsAsPendingWorkAndAFlushWaitsForIt() async {
        let (window, sleeper, log) = makeWindow()
        let gate = AsyncGate()
        #expect(!window.hasPendingWork)
        offer(window, "a", log: log, gate: gate)
        #expect(window.hasPendingWork)
        #expect(await eventually { sleeper.pendingCount == 1 })

        // The window ends on its own: nothing is open any more, the request is still on its way.
        sleeper.releaseAll()
        #expect(await eventually { gate.waiterCount == 1 })
        #expect(!window.isOpen)
        #expect(window.hasPendingWork, "an app going to the background must still ask for time for this request")

        var finished = false
        let flush = Task {
            await window.flush()
            finished = true
        }
        await drainMainActor()
        #expect(!finished, "the flush waits for a commit that was settled earlier")
        gate.open()
        await flush.value
        #expect(log.events == ["commit a"])
        #expect(!window.hasPendingWork)
    }
}
