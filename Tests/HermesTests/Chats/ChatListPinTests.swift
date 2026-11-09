import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Pins are local first: the local store is the source of truth for the UI, the server request is best effort.
@MainActor
struct ChatListPinTests {
    private static let forbidden = DashboardError.http(status: 403, detail: "permission_denied")

    private struct Rig {
        let model: ChatListViewModel
        let dashboard: FakeDashboard
        let sleeper: ManualSleeper
        let pins: LocalPinStore
    }

    private func makeRig(
        sessions: [SessionSummary],
        defaults: UserDefaults = TestDefaults.make(),
        server: String = "https://one.example",
        pinGate: AsyncGate? = nil
    ) -> Rig {
        let base = FakeDashboard()
        base.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: sessions.count)) }
        let sleeper = ManualSleeper()
        base.update { $0.pinGate = pinGate }
        let pins = LocalPinStore(server: server, defaults: defaults)
        let model = ChatListViewModel(
            dashboard: base, gateway: FakeGateway(), pins: pins,
            sleep: sleeper.sleep, now: { testNow }, calendar: .testUTC
        )
        return Rig(model: model, dashboard: base, sleeper: sleeper, pins: pins)
    }

    private func setServerRows(_ rig: Rig, _ rows: [SessionSummary]) {
        rig.dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: rows, total: rows.count)) }
    }

    private func pinnedIDs(_ model: ChatListViewModel) -> [String] {
        model.sections.first { $0.key == .pinned }?.sessions.map(\.id) ?? []
    }

    private func row(_ model: ChatListViewModel, _ id: String) -> SessionSummary {
        model.sessions.first { $0.id == id }!
    }

    // MARK: Local first

    @Test func aLocalPinSurvivesAServerRefusalWithoutAToastOrRollback() async {
        let rig = makeRig(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2)])
        await rig.model.loadIfNeeded()
        rig.dashboard.update { $0.mutationError = Self.forbidden }

        await rig.model.togglePin(row(rig.model, "a"))
        #expect(rig.dashboard.calls.contains("setPinned(true,a)"), "the server was asked")
        #expect(row(rig.model, "a").pinned)
        #expect(pinnedIDs(rig.model) == ["a"])
        #expect(rig.model.toast == nil)

        // The server never learned about the pin; a refetch must not hide it.
        await rig.model.refresh()
        #expect(row(rig.model, "a").pinned)
        #expect(pinnedIDs(rig.model) == ["a"])
        #expect(rig.model.toast == nil)
    }

    @Test func theLocalPinShowsWhileTheServerRequestIsStillInFlight() async {
        let pinGate = AsyncGate()
        let rig = makeRig(sessions: [makeSession("a")], pinGate: pinGate)
        await rig.model.loadIfNeeded()

        let pin = Task { await rig.model.togglePin(row(rig.model, "a")) }
        #expect(await eventually { pinGate.waiterCount == 1 })
        #expect(row(rig.model, "a").pinned)
        pinGate.open()
        await pin.value
        #expect(row(rig.model, "a").pinned)
    }

    @Test func unpinningAServerPinnedRowStaysUnpinnedWhenTheServerRefuses() async {
        let rig = makeRig(sessions: [makeSession("a", pinned: true), makeSession("b", hoursAgo: 2)])
        await rig.model.loadIfNeeded()
        #expect(pinnedIDs(rig.model) == ["a"])
        rig.dashboard.update { $0.mutationError = Self.forbidden }

        await rig.model.togglePin(row(rig.model, "a"))
        #expect(rig.dashboard.calls.contains("setPinned(false,a)"))
        #expect(!row(rig.model, "a").pinned)
        #expect(pinnedIDs(rig.model).isEmpty)
        #expect(rig.model.toast == nil)

        await rig.model.refresh()   // the server still reports the pin
        #expect(!row(rig.model, "a").pinned, "the override hides the server pin")
        #expect(pinnedIDs(rig.model).isEmpty)
    }

    @Test func anUnpinShowsBeforeTheServerHasAnswered() async {
        let pinGate = AsyncGate()
        let rig = makeRig(sessions: [makeSession("a", pinned: true)], pinGate: pinGate)
        await rig.model.loadIfNeeded()

        let unpin = Task { await rig.model.togglePin(row(rig.model, "a")) }
        #expect(await eventually { pinGate.waiterCount == 1 })
        #expect(!row(rig.model, "a").pinned)
        await rig.model.refresh()   // the server still says pinned: the answer to the request is outstanding
        #expect(!row(rig.model, "a").pinned)
        pinGate.open()
        await unpin.value
    }

    @Test func theUnpinOverrideEndsOnceTheServerReportsTheRowUnpinned() async {
        let rig = makeRig(sessions: [makeSession("a", pinned: true)])
        await rig.model.loadIfNeeded()
        rig.dashboard.update { $0.mutationError = Self.forbidden }
        await rig.model.togglePin(row(rig.model, "a"))
        #expect(rig.pins.overrides.count == 1)

        setServerRows(rig, [makeSession("a", pinned: false)])
        await rig.model.refresh()
        #expect(rig.pins.overrides.isEmpty, "a fetch that shows the row unpinned retires the override")
        #expect(!row(rig.model, "a").pinned)

        // A pin made later on the server (or in Desktop) is not hidden for good.
        setServerRows(rig, [makeSession("a", pinned: true)])
        await rig.model.refresh()
        #expect(row(rig.model, "a").pinned)
        #expect(pinnedIDs(rig.model) == ["a"])
    }

    @Test func aNewLocalPinClearsTheOverride() async {
        let rig = makeRig(sessions: [makeSession("a", pinned: true)])
        await rig.model.loadIfNeeded()
        rig.dashboard.update { $0.mutationError = Self.forbidden }

        await rig.model.togglePin(row(rig.model, "a"))   // unpin: override
        #expect(!row(rig.model, "a").pinned)
        await rig.model.togglePin(row(rig.model, "a"))   // pin again
        #expect(row(rig.model, "a").pinned)
        #expect(rig.pins.overrides.isEmpty)
        #expect(rig.pins.pinned.map(\.id) == ["a"])
    }

    // MARK: Ordering

    @Test func pinnedOrderIsLocalMostRecentFirstThenServerOnlyPinsInServerOrder() async {
        let rig = makeRig(sessions: [
            makeSession("server1", pinned: true, hoursAgo: 5),
            makeSession("a", hoursAgo: 1),
            makeSession("b", hoursAgo: 2),
            makeSession("server2", pinned: true, hoursAgo: 3),
            makeSession("c", hoursAgo: 4),
        ])
        await rig.model.loadIfNeeded()
        #expect(pinnedIDs(rig.model) == ["server1", "server2"])

        await rig.model.togglePin(row(rig.model, "b"))
        await rig.model.togglePin(row(rig.model, "c"))
        await rig.model.togglePin(row(rig.model, "a"))
        #expect(pinnedIDs(rig.model) == ["a", "c", "b", "server1", "server2"])
        #expect(rig.model.sections.map(\.title) == ["Pinned"])

        // An unpinned row goes back to its date group below the pinned section.
        await rig.model.togglePin(row(rig.model, "c"))
        #expect(pinnedIDs(rig.model) == ["a", "b", "server1", "server2"])
        #expect(rig.model.sections.last?.sessions.map(\.id) == ["c"])
    }

    @Test func searchResultsUseTheSameEffectivePinnedFlagAsTheList() async {
        let rig = makeRig(sessions: [makeSession("a", title: "Alpha"), makeSession("b", title: "Alpine", pinned: true, hoursAgo: 2)])
        await rig.model.loadIfNeeded()
        // Two rows that exist only in the server search: one pinned on the server, one not.
        let serverPinned = makeSession("remote1", title: "Alpaca", pinned: true, hoursAgo: 24 * 100)
        let plain = makeSession("remote2", title: "Alpen", hoursAgo: 24 * 101)
        rig.dashboard.update { $0.searchResult = .success([serverPinned, plain]) }
        rig.model.searchText = "alp"
        #expect(await eventually { rig.sleeper.pendingCount == 1 })
        rig.sleeper.releaseAll()
        #expect(await eventually { rig.model.visibleSessions.contains { $0.id == "remote2" } })
        func visible(_ id: String) -> SessionSummary? { rig.model.visibleSessions.first { $0.id == id } }
        #expect(visible("remote1")?.pinned == true)
        #expect(visible("remote2")?.pinned == false)

        await rig.model.togglePin(plain)          // local pin of a search-only row
        await rig.model.togglePin(serverPinned)   // local unpin of a search-only server pin
        await rig.model.togglePin(row(rig.model, "a"))   // a loaded row, shown through the search
        #expect(visible("remote2")?.pinned == true)
        #expect(visible("remote1")?.pinned == false)
        #expect(visible("a")?.pinned == true)
        #expect(
            rig.model.sections.first { $0.key == .pinned }?.sessions.map(\.id) == ["a", "remote2", "b"],
            "most recent local pin first, then the server-only pin"
        )
    }

    // MARK: Persistence and accounts

    @Test func pinsAndOverridesSurviveRecreatingTheViewModel() async {
        let defaults = TestDefaults.make()
        let sessions = [makeSession("a"), makeSession("b", pinned: true, hoursAgo: 2), makeSession("c", hoursAgo: 3)]
        let first = makeRig(sessions: sessions, defaults: defaults)
        await first.model.loadIfNeeded()
        first.dashboard.update { $0.mutationError = Self.forbidden }
        await first.model.togglePin(row(first.model, "a"))   // pin a locally
        await first.model.togglePin(row(first.model, "b"))   // unpin the server pin b

        let second = makeRig(sessions: sessions, defaults: defaults)
        await second.model.loadIfNeeded()
        #expect(row(second.model, "a").pinned)
        #expect(!row(second.model, "b").pinned)
        #expect(pinnedIDs(second.model) == ["a"])
    }

    @Test func eachServerKeepsItsOwnPins() {
        let defaults = TestDefaults.make()
        let one = LocalPinStore(server: "https://one.example", defaults: defaults)
        one.setPinned(true, id: "a", profile: nil)

        let other = LocalPinStore(server: "https://two.example", defaults: defaults)
        #expect(!other.effectivePinned(makeSession("a")))
        #expect(other.pinned.isEmpty)

        let again = LocalPinStore(server: "https://one.example", defaults: defaults)
        #expect(again.effectivePinned(makeSession("a")))
    }

    @Test func aPinBelongsToItsProfile() {
        let pins = LocalPinStore(server: "https://one.example", defaults: TestDefaults.make())
        pins.setPinned(true, id: "a", profile: "work")
        #expect(pins.effectivePinned(SessionSummary(id: "a", profile: "work")))
        #expect(!pins.effectivePinned(SessionSummary(id: "a")))
    }

    // MARK: Delete and archive

    @Test func deletingOrArchivingASessionDropsItsLocalPin() async {
        let rig = makeRig(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2), makeSession("c", pinned: true, hoursAgo: 3)])
        await rig.model.loadIfNeeded()
        await rig.model.togglePin(row(rig.model, "a"))
        await rig.model.togglePin(row(rig.model, "b"))
        await rig.model.togglePin(row(rig.model, "c"))   // override of the server pin
        #expect(rig.pins.pinned.map(\.id) == ["a", "b"])
        #expect(rig.pins.overrides.map(\.id) == ["c"])

        rig.model.delete(row(rig.model, "a"))
        await rig.model.undoWindow.flush()
        rig.model.archive(row(rig.model, "b"))
        await rig.model.undoWindow.flush()
        rig.model.delete(row(rig.model, "c"))
        await rig.model.undoWindow.flush()
        #expect(rig.pins.pinned.isEmpty)
        #expect(rig.pins.overrides.isEmpty)
    }

    @Test func thePinStaysWhileTheDeleteCanStillBeUndoneAndAfterItIsTakenBack() async {
        let rig = makeRig(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2)])
        await rig.model.loadIfNeeded()
        await rig.model.togglePin(row(rig.model, "a"))

        rig.model.delete(row(rig.model, "a"))
        #expect(rig.pins.pinned.map(\.id) == ["a"], "the pin goes with a delete that happened, not before")
        rig.model.undoWindow.undo()
        await rig.model.undoWindow.flush()

        #expect(rig.pins.pinned.map(\.id) == ["a"])
        #expect(pinnedIDs(rig.model) == ["a"], "the row is back in the Pinned section")
        #expect(!rig.dashboard.calls.contains("delete(a)"))
    }

    @Test func aRefusedDeleteKeepsThePin() async {
        let rig = makeRig(sessions: [makeSession("a")])
        await rig.model.loadIfNeeded()
        await rig.model.togglePin(row(rig.model, "a"))
        rig.dashboard.update { $0.mutationError = DashboardError.unreachable("down") }

        rig.model.delete(row(rig.model, "a"))
        await rig.model.undoWindow.flush()

        #expect(rig.pins.pinned.map(\.id) == ["a"])
        #expect(pinnedIDs(rig.model) == ["a"])
    }

    @Test func forgettingASessionIsPersisted() {
        let defaults = TestDefaults.make()
        let pins = LocalPinStore(server: "https://one.example", defaults: defaults)
        pins.setPinned(true, id: "a", profile: nil)
        pins.setPinned(true, id: "b", profile: nil)
        pins.forget(SessionKey(id: "a", profile: nil))
        #expect(LocalPinStore(server: "https://one.example", defaults: defaults).pinned.map(\.id) == ["b"])
    }
}
