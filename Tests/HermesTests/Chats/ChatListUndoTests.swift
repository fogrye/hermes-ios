import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Delete and Archive in the Chats list: the row leaves once, "Chat deleted · Undo" offers it back, and the server hears
/// of it only when the undo window settles.
@MainActor
struct ChatListUndoTests {
    private struct Rig {
        let model: ChatListViewModel
        let dashboard: FakeDashboard
        let sleeper: ManualSleeper
    }

    private func makeRig(_ sessions: [SessionSummary]) async -> Rig {
        let dashboard = FakeDashboard()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: sessions.count)) }
        let sleeper = ManualSleeper()
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: FakeGateway(), pins: .isolated(), sleep: sleeper.sleep, now: { testNow }, calendar: .testUTC
        )
        await model.loadIfNeeded()
        return Rig(model: model, dashboard: dashboard, sleeper: sleeper)
    }

    private func abc() -> [SessionSummary] {
        [makeSession("a"), makeSession("b", hoursAgo: 2), makeSession("c", hoursAgo: 3)]
    }

    @Test func deleteTakesTheRowOutOnceAndOffersItBack() async {
        let rig = await makeRig(abc())
        rig.model.delete(rig.model.sessions[1])

        #expect(rig.model.sessions.map(\.id) == ["a", "c"])
        #expect(rig.model.undoWindow.notice?.message == "Chat deleted")
        #expect(!rig.dashboard.calls.contains("delete(b)"))
        await drainMainActor()
        #expect(rig.model.sessions.map(\.id) == ["a", "c"], "the row does not come back while the toast is up")
        #expect(rig.model.toast == nil)
    }

    @Test func archiveSaysArchivedAndItsUndoSendsNothing() async {
        let rig = await makeRig(abc())
        rig.model.archive(rig.model.sessions[0])
        #expect(rig.model.undoWindow.notice?.message == "Chat archived")
        #expect(rig.model.sessions.map(\.id) == ["b", "c"])

        rig.model.undoWindow.undo()
        await rig.model.undoWindow.flush()
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"])
        #expect(!rig.dashboard.calls.contains { $0.hasPrefix("setArchived") })
    }

    @Test func undoPutsTheRowBackInPlaceAndNothingIsSent() async {
        let rig = await makeRig(abc())
        rig.model.delete(rig.model.sessions[1])
        rig.model.undoWindow.undo()

        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"], "back at its old position")
        #expect(rig.model.undoWindow.notice == nil)
        await rig.model.undoWindow.flush()
        #expect(!rig.dashboard.calls.contains("delete(b)"))

        await rig.model.refresh()
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"], "the next fetch keeps it")
    }

    @Test func theWindowEndingSendsTheDeleteAndTheRowStaysGone() async {
        let rig = await makeRig(abc())
        rig.model.delete(rig.model.sessions[1])
        #expect(await eventually { rig.sleeper.pendingCount == 1 })

        rig.sleeper.releaseAll()
        #expect(await eventually { rig.dashboard.calls.contains("delete(b)") })
        #expect(rig.model.sessions.map(\.id) == ["a", "c"])
        #expect(rig.model.toast == nil)
    }

    @Test func leavingTheScreenOrBackgroundingFlushesTheOpenDelete() async {
        let rig = await makeRig(abc())
        rig.model.archive(rig.model.sessions[2])
        await rig.model.undoWindow.flush()

        #expect(rig.dashboard.calls.contains("setArchived(true,c)"))
        #expect(rig.model.undoWindow.notice == nil)
        #expect(rig.model.sessions.map(\.id) == ["a", "b"])
    }

    @Test func aFailedDeleteRestoresTheRowInPlaceAndShowsAnErrorToast() async {
        let rig = await makeRig(abc())
        rig.dashboard.update { $0.mutationError = DashboardError.unreachable("down") }
        rig.model.delete(rig.model.sessions[1])
        #expect(rig.model.sessions.map(\.id) == ["a", "c"])

        await rig.model.undoWindow.flush()
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"], "nothing is lost: the row is back where it was")
        #expect(rig.model.toast?.text == "Delete failed")
        #expect(rig.model.toast?.style == .error)
    }

    @Test func aRefreshDuringTheWindowNeitherBringsTheRowBackNorLosesNewerData() async {
        let rig = await makeRig(abc())
        rig.model.delete(rig.model.sessions[1])

        rig.dashboard.update {
            $0.sessionsResult = .success(SessionPage(
                sessions: [makeSession("a"), makeSession("b", title: "Renamed elsewhere", hoursAgo: 2), makeSession("c", hoursAgo: 3)],
                total: 3
            ))
        }
        await rig.model.refresh()
        #expect(rig.model.sessions.map(\.id) == ["a", "c"], "a fetch that still lists the row does not resurrect it")

        rig.model.undoWindow.undo()
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"])
        #expect(rig.model.sessions[1].title == "Renamed elsewhere", "Undo restores the row as the newest fetch saw it")
    }

    @Test func aSecondDeleteSendsTheFirstAtOnce() async {
        let rig = await makeRig(abc())
        rig.model.delete(rig.model.sessions[0])
        rig.model.delete(rig.model.sessions[0])

        #expect(await eventually { rig.dashboard.calls.contains("delete(a)") })
        #expect(!rig.dashboard.calls.contains("delete(b)"), "the newest is still open")
        #expect(rig.model.sessions.map(\.id) == ["c"])

        rig.model.undoWindow.undo()
        #expect(rig.model.sessions.map(\.id) == ["b", "c"], "Undo returns the newest only")
        await rig.model.undoWindow.flush()
    }

    @Test func aChatTheListHasNotLoadedIsDeletedTheSameWay() async {
        let rig = await makeRig(abc())
        rig.model.delete(key: SessionKey(id: "elsewhere", profile: nil))
        #expect(rig.model.undoWindow.notice?.message == "Chat deleted")
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"])
        #expect(!rig.dashboard.calls.contains("delete(elsewhere)"))

        await rig.model.undoWindow.flush()
        #expect(rig.dashboard.calls.contains("delete(elsewhere)"))
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"])
    }

    @Test func aChatScreenThatClosesLetsTheRowGoOnceTheListIsInView() async {
        let rig = await makeRig(abc())
        rig.model.delete(closing: SessionKey(id: "b", profile: nil))
        #expect(await eventually { rig.sleeper.pendingCount == 1 })
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"], "the row is still there while the screen pops")
        #expect(rig.model.undoWindow.notice == nil)

        rig.sleeper.releaseAll()
        #expect(await eventually { rig.model.undoWindow.notice?.message == "Chat deleted" })
        #expect(rig.model.sessions.map(\.id) == ["a", "c"])
        await rig.model.undoWindow.flush()
        #expect(rig.dashboard.calls.contains("delete(b)"))
    }

    @Test func undoRestoresARowThatOnlyTheSearchResultHeld() async {
        let rig = await makeRig([makeSession("a", title: "Alpha")])
        let remote = makeSession("remote", title: "Remote xylophone", hoursAgo: 24 * 100)
        rig.dashboard.update { $0.searchResult = .success([remote]) }
        rig.model.searchText = "xylo"
        #expect(await eventually { rig.sleeper.pendingCount == 1 })
        rig.sleeper.releaseAll()
        #expect(await eventually { rig.model.visibleSessions.contains { $0.id == "remote" } })

        rig.model.delete(remote)
        #expect(rig.model.visibleSessions.isEmpty)
        rig.model.undoWindow.undo()
        #expect(rig.model.visibleSessions.map(\.id) == ["remote"])
        await rig.model.undoWindow.flush()
        #expect(!rig.dashboard.calls.contains("delete(remote)"))
    }

    // MARK: A chat whose turn runs is stopped first

    private func runningRig() async -> (model: ChatListViewModel, dashboard: FakeDashboard, gateway: FakeGateway, sleeper: ManualSleeper) {
        let dashboard = FakeDashboard()
        let sessions = abc()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: sessions.count)) }
        let gateway = FakeGateway()
        gateway.update { $0.activeSessions = [ActiveSession(runtimeID: "rt-b", storedID: "b", status: "working")] }
        let sleeper = ManualSleeper()
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: gateway, pins: .isolated(), sleep: sleeper.sleep, now: { testNow }, calendar: .testUTC
        )
        model.isTurnRunning = { $0.id == "b" }
        await model.loadIfNeeded()
        return (model, dashboard, gateway, sleeper)
    }

    @Test func deletingAChatThatStreamsStopsItAtOnceAndDeletesOnceTheTurnIsOver() async {
        let rig = await runningRig()
        rig.model.delete(rig.model.sessions[1])
        #expect(rig.model.undoWindow.notice?.message == "Reply stopped · chat deleted")
        #expect(await eventually { rig.gateway.calls.contains("interrupt(rt-b)") }, "stopped at the tap, not when the window ends")
        #expect(!rig.dashboard.calls.contains("delete(b)"))

        // The window ends while the turn still runs: the delete waits for the turn.
        #expect(await eventually { rig.sleeper.pendingCount == 2 })
        rig.sleeper.releaseAll()
        await drainMainActor()
        #expect(!rig.dashboard.calls.contains("delete(b)"), "the turn is still running")

        rig.gateway.update { $0.activeSessions = [] }
        #expect(await eventually { rig.sleeper.pendingCount > 0 })
        rig.sleeper.releaseAll()
        #expect(await eventually { rig.dashboard.calls.contains("delete(b)") })
        #expect(rig.model.sessions.map(\.id) == ["a", "c"])
        #expect(rig.model.toast == nil)
    }

    @Test func undoAfterTheStopRestoresTheChatAndSendsNoDelete() async {
        let rig = await runningRig()
        rig.model.delete(rig.model.sessions[1])
        #expect(await eventually { rig.gateway.calls.contains("interrupt(rt-b)") })
        rig.model.undoWindow.undo()
        #expect(rig.model.sessions.map(\.id) == ["a", "b", "c"])
        rig.gateway.update { $0.activeSessions = [] }
        rig.sleeper.releaseAll()
        await drainMainActor()
        #expect(!rig.dashboard.calls.contains("delete(b)"))
    }

    @Test func aChatThatDoesNotRunIsDeletedWithoutAStop() async {
        let rig = await runningRig()
        rig.model.delete(rig.model.sessions[0])
        #expect(rig.model.undoWindow.notice?.message == "Chat deleted")
        await rig.model.undoWindow.flush()
        #expect(rig.dashboard.calls.contains("delete(a)"))
        #expect(!rig.gateway.calls.contains { $0.hasPrefix("interrupt") })
    }
}
