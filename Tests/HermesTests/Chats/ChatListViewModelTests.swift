import Foundation
import HermesCore
import Testing
@testable import Hermes

extension Calendar {
    /// Gregorian, UTC, English: every date test is independent of the machine's settings.
    static let testUTC: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()
}

/// 2026-11-05 14:00 UTC (a Thursday).
let testNow: Date = Calendar.testUTC.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 14))!

func makeSession(
    _ id: String,
    title: String? = nil,
    preview: String? = nil,
    pinned: Bool = false,
    archived: Bool = false,
    hidden: Bool = false,
    unread: Bool = false,
    isActive: Bool = false,
    hoursAgo: Double = 1
) -> SessionSummary {
    SessionSummary(
        id: id, title: title ?? "Chat \(id)", preview: preview, pinned: pinned, archived: archived, unread: unread,
        hidden: hidden, isActive: isActive, lastActive: testNow.addingTimeInterval(-hoursAgo * 3_600)
    )
}

@MainActor
struct ChatListViewModelTests {
    @MainActor struct Harness {
        let model: ChatListViewModel
        let dashboard: FakeDashboard
        let gateway: FakeGateway
        let sleeper: ManualSleeper

        var listCalls: [String] { dashboard.calls.filter { $0.hasPrefix("listSessions") } }
        var searchCalls: [String] { dashboard.calls.filter { $0.hasPrefix("search(") } }
    }

    private func makeHarness(
        sessions: [SessionSummary] = [],
        total: Int? = nil,
        pageSize: Int = 40
    ) -> Harness {
        let dashboard = FakeDashboard()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: total ?? sessions.count)) }
        let gateway = FakeGateway()
        let sleeper = ManualSleeper()
        var configuration = ChatListViewModel.Configuration()
        configuration.pageSize = pageSize
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: gateway, pins: .isolated(), configuration: configuration,
            sleep: sleeper.sleep, now: { testNow }, calendar: .testUTC
        )
        return Harness(model: model, dashboard: dashboard, gateway: gateway, sleeper: sleeper)
    }

    // MARK: Loading and grouping

    @Test func firstLoadGroupsPinnedFirstThenByDate() async {
        let h = makeHarness(sessions: [
            makeSession("today", hoursAgo: 2),
            makeSession("yesterday", hoursAgo: 20),
            makeSession("old-pin", pinned: true, hoursAgo: 24 * 90),
            makeSession("week", hoursAgo: 24 * 4),
        ])
        #expect(h.model.loadState == .idle)
        await h.model.loadIfNeeded()

        #expect(h.model.loadState == .loaded)
        #expect(h.model.sections.map(\.title) == ["Pinned", "Today", "Yesterday", "Previous 7 days"])
        #expect(h.model.sections.first?.sessions.map(\.id) == ["old-pin"])
    }

    @Test func hiddenAndArchivedRowsNeverAppear() async {
        let h = makeHarness(sessions: [
            makeSession("visible"),
            makeSession("bot-chat", title: "Bot Chat", hidden: true),
            makeSession("archived", archived: true),
        ])
        await h.model.loadIfNeeded()
        #expect(h.model.sessions.map(\.id) == ["visible"])
    }

    @Test func loadIfNeededRunsOnce() async {
        let h = makeHarness(sessions: [makeSession("a")])
        await h.model.loadIfNeeded()
        await h.model.loadIfNeeded()
        #expect(h.listCalls == ["listSessions(offset:0)"])
    }

    @Test func failedFirstLoadShowsFailureAndRetryRecovers() async {
        let h = makeHarness()
        h.dashboard.update { $0.sessionsResult = .failure(DashboardError.unreachable("down")) }
        await h.model.loadIfNeeded()
        #expect(h.model.loadState == .failed("Couldn't load sessions"))

        h.dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: [makeSession("a")], total: 1)) }
        await h.model.refresh()
        #expect(h.model.loadState == .loaded)
        #expect(h.model.sessions.map(\.id) == ["a"])
    }

    @Test func failedRefreshKeepsRowsAndToasts() async {
        let h = makeHarness(sessions: [makeSession("a")])
        await h.model.loadIfNeeded()
        h.dashboard.update { $0.sessionsResult = .failure(DashboardError.unreachable("down")) }
        await h.model.refresh()

        #expect(h.model.sessions.map(\.id) == ["a"])
        #expect(h.model.loadState == .loaded)
        #expect(h.model.toast?.text == "Couldn't load sessions")
    }

    // MARK: Pagination and pinned back-fill

    /// What the list does when `session`'s row appears: a row of the prefetch trigger asks for the next page.
    private func appears(_ session: SessionSummary, in model: ChatListViewModel) async {
        if model.prefetchTrigger(in: model.sections(now: testNow)).contains(session.key) { await model.nearEndAppeared() }
    }

    @Test func scrollingToTheEndLoadsTheNextPageOnce() async throws {
        let first = (0..<40).map { makeSession("s\($0)", hoursAgo: Double($0)) }
        let second = (40..<80).map { makeSession("s\($0)", hoursAgo: Double($0)) }
        let third = (80..<100).map { makeSession("s\($0)", hoursAgo: Double($0)) }
        let h = makeHarness(sessions: first, total: 100)
        h.dashboard.update {
            $0.sessionsByOffset[40] = .success(SessionPage(sessions: second, total: 100))
            $0.sessionsByOffset[80] = .success(SessionPage(sessions: third, total: 100))
        }
        await h.model.loadIfNeeded()
        #expect(h.model.canLoadMore)

        await appears(first[0], in: h.model)
        #expect(h.listCalls == ["listSessions(offset:0)"], "rows far from the end must not trigger a load")

        await appears(try #require(first.last), in: h.model)
        #expect(h.model.sessions.count == 80)
        #expect(h.listCalls.last == "listSessions(offset:40)")
        #expect(h.model.canLoadMore)

        await appears(try #require(second.last), in: h.model)
        #expect(h.model.sessions.count == 100)
        #expect(!h.model.canLoadMore)

        await appears(try #require(third.last), in: h.model)
        #expect(h.listCalls.count == 3, "no request once everything is loaded")
    }

    @Test func refreshReloadsEveryPageTheUserHasScrolledThrough() async throws {
        let first = (0..<3).map { makeSession("s\($0)", hoursAgo: Double($0)) }
        let second = (3..<6).map { makeSession("s\($0)", hoursAgo: Double($0)) }
        let h = makeHarness(sessions: first, total: 6, pageSize: 3)
        h.dashboard.update { $0.sessionsByOffset[3] = .success(SessionPage(sessions: second, total: 6)) }
        await h.model.loadIfNeeded()
        await h.model.loadMore()
        #expect(h.model.sessions.count == 6)

        h.dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: first + second, total: 6)) }
        await h.model.refresh()
        #expect(h.dashboard.state.withLock { $0.sessionLimits } == [3, 3, 6])
        #expect(h.model.sessions.count == 6)
    }

    @Test func pinnedRowsBackFilledBeyondTheLimitAreKeptAndNotDuplicated() async {
        let recents = (0..<3).map { makeSession("r\($0)", hoursAgo: Double($0 + 1)) }
        let oldPin = makeSession("pin", pinned: true, hoursAgo: 24 * 400)
        let next = (3..<6).map { makeSession("r\($0)", hoursAgo: Double($0 + 1)) }
        let h = makeHarness(sessions: recents + [oldPin], total: 10, pageSize: 3)
        h.dashboard.update { $0.sessionsByOffset[3] = .success(SessionPage(sessions: next + [oldPin], total: 10)) }

        await h.model.loadIfNeeded()
        #expect(h.model.sessions.count == 4, "the back-filled pin must not be trimmed to the page size")
        #expect(h.model.sections.first?.title == "Pinned")

        await h.model.loadMore()
        #expect(h.model.sessions.filter { $0.id == "pin" }.count == 1)
        #expect(h.model.sessions.count == 7)
    }

    // MARK: Search

    @Test func searchFiltersLocallyAtOnceAndQueriesTheServerAfterTheDebounce() async {
        let h = makeHarness(sessions: [
            makeSession("a", title: "Fruit salad", preview: "apples"),
            makeSession("b", title: "Taxes", preview: "forms"),
        ])
        await h.model.loadIfNeeded()

        h.model.searchText = "f"
        h.model.searchText = "fr"
        h.model.searchText = "fru"
        #expect(h.model.visibleSessions.map(\.id) == ["a"], "local filter is immediate")
        #expect(h.searchCalls.isEmpty, "no server request before the debounce elapses")
        #expect(await eventually { h.sleeper.pendingCount == 1 })

        let remote = makeSession("remote", title: "Frugal living")
        h.dashboard.update { $0.searchResult = .success([remote]) }
        h.sleeper.releaseAll()
        #expect(await eventually { h.model.visibleSessions.contains { $0.id == "remote" } })

        #expect(h.searchCalls == ["search(fru)"], "keystrokes inside the window collapse into one request")
        #expect(Set(h.model.visibleSessions.map(\.id)) == ["a", "remote"])
        #expect(h.sleeper.requestedDurations.last == .milliseconds(200))
    }

    @Test func theListMergesEveryProfileAndSearchAsksEachAgentSeparately() async {
        let h = makeHarness(sessions: [makeSession("a", title: "Alpha")])
        h.model.agentProfiles = { ["scout", "writer"] }
        await h.model.loadIfNeeded()
        #expect(h.dashboard.state.withLock { $0.listProfiles } == [ProfileScope.all])

        let scout = SessionSummary(id: "s1", title: "Scout xylo", profile: "scout", isDefaultProfile: false, lastActive: testNow)
        let scout2 = SessionSummary(id: "s2", title: "Scout xylo 2", profile: "scout", isDefaultProfile: false, lastActive: testNow)
        let mine = makeSession("d1", title: "Mine xylo")
        h.dashboard.update {
            $0.searchByProfile = [
                "": .success([mine]), "scout": .success([scout, scout2]), "writer": .failure(DashboardError.unreachable("down")),
            ]
        }
        h.model.searchText = "xylo"
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        h.sleeper.releaseAll()
        #expect(await eventually { h.model.visibleSessions.contains { $0.id == "s2" } })

        let searched = h.dashboard.state.withLock { $0.searchProfiles }
        #expect(Set(searched.map { $0 ?? "" }) == ["", "scout", "writer"])
        // Interleaved by rank: each profile's own best match first; the agent that failed to answer is skipped.
        #expect(h.model.visibleSessions.map(\.id) == ["d1", "s1", "s2"])
        #expect(h.model.toast == nil)
    }

    @Test func searchMatchesPreviewTextCaseInsensitively() async {
        let h = makeHarness(sessions: [
            makeSession("a", title: "One", preview: "Discussing KUBERNETES"),
            makeSession("b", title: "Two", preview: "nothing"),
        ])
        await h.model.loadIfNeeded()
        h.model.searchText = "kubernetes"
        #expect(h.model.visibleSessions.map(\.id) == ["a"])
    }

    @Test func clearingTheSearchRestoresEverythingAndDropsStaleResults() async {
        let h = makeHarness(sessions: [makeSession("a", title: "Alpha"), makeSession("b", title: "Beta")])
        await h.model.loadIfNeeded()
        h.model.searchText = "alp"
        #expect(h.model.isSearching)
        h.model.searchText = ""
        #expect(!h.model.isSearching)
        #expect(h.model.visibleSessions.count == 2)
        #expect(!h.model.isSearchingServer)
        #expect(await eventually { h.sleeper.pendingCount == 0 }, "the cancelled debounce must not linger")
    }

    @Test func serverSearchFailureLeavesTheLocalFilterWorking() async {
        let h = makeHarness(sessions: [makeSession("a", title: "Alpha")])
        await h.model.loadIfNeeded()
        h.dashboard.update { $0.searchResult = .failure(DashboardError.unreachable("down")) }
        h.model.searchText = "alp"
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        h.sleeper.releaseAll()
        #expect(await eventually { !h.model.isSearchingServer })
        #expect(h.model.searchFailed, "said, so the board can tell a failed search from an empty one")
        #expect(h.model.visibleSessions.map(\.id) == ["a"])
        #expect(h.model.toast == nil)
    }

    // MARK: Optimistic mutations

    @Test func pinningUpdatesTheRowAndCallsTheServer() async {
        let h = makeHarness(sessions: [makeSession("a"), makeSession("b")])
        await h.model.loadIfNeeded()
        let a = h.model.sessions[0]

        await h.model.togglePin(a)
        #expect(h.model.sessions.first { $0.id == "a" }?.pinned == true)
        #expect(h.dashboard.calls.contains("setPinned(true,a)"))
        #expect(h.model.sections.first?.title == "Pinned")
        #expect(h.model.toast == nil)
    }

    @Test func archiveRemovesTheRowAtOnceAndFailureReinsertsItWhereItWas() async {
        let h = makeHarness(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2), makeSession("c", hoursAgo: 3)])
        await h.model.loadIfNeeded()
        let b = h.model.sessions[1]

        h.model.archive(b)
        #expect(h.model.sessions.map(\.id) == ["a", "c"])
        #expect(!h.dashboard.calls.contains("setArchived(true,b)"), "nothing is sent while the undo window is open")
        await h.model.undoWindow.flush()
        #expect(h.dashboard.calls.contains("setArchived(true,b)"))
        #expect(h.model.sessions.map(\.id) == ["a", "c"])

        h.dashboard.update { $0.mutationError = DashboardError.unreachable("down") }
        h.model.archive(h.model.sessions[0])
        await h.model.undoWindow.flush()
        #expect(h.model.sessions.map(\.id) == ["a", "c"], "failed archive restores the row at its old index")
        #expect(h.model.toast?.text == "Archive failed")
    }

    @Test func deleteRemovesTheRowAtOnceAndRollsBackOnFailure() async {
        let h = makeHarness(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2)])
        await h.model.loadIfNeeded()

        h.model.delete(h.model.sessions[1])
        #expect(h.model.sessions.map(\.id) == ["a"])
        #expect(!h.dashboard.calls.contains("delete(b)"), "nothing is sent while the undo window is open")
        await h.model.undoWindow.flush()
        #expect(h.dashboard.calls.contains("delete(b)"))
        #expect(h.model.sessions.map(\.id) == ["a"])

        h.dashboard.update { $0.mutationError = DashboardError.unreachable("down") }
        h.model.delete(h.model.sessions[0])
        await h.model.undoWindow.flush()
        #expect(h.model.sessions.map(\.id) == ["a"])
        #expect(h.model.toast?.text == "Delete failed")
    }

    @Test func renameTrimsAndAnEmptyTitleClears() async {
        let h = makeHarness(sessions: [makeSession("a", title: "Old")])
        await h.model.loadIfNeeded()

        await h.model.rename(h.model.sessions[0], to: "  New name  ")
        #expect(h.model.sessions[0].title == "New name")
        #expect(h.dashboard.calls.contains("rename(a,New name)"))

        await h.model.rename(h.model.sessions[0], to: "   ")
        #expect(h.model.sessions[0].title == nil)
        #expect(h.model.sessions[0].displayTitle == "Untitled session")
        #expect(h.dashboard.calls.contains("rename(a,nil)"))
    }

    @Test func aFailedRenameRestoresTheOldTitle() async {
        let h = makeHarness(sessions: [makeSession("a", title: "Old")])
        await h.model.loadIfNeeded()
        h.dashboard.update { $0.mutationError = DashboardError.unreachable("down") }

        await h.model.rename(h.model.sessions[0], to: "New")
        #expect(h.model.sessions[0].title == "Old")
        #expect(h.model.toast?.text == "Rename failed")
    }

    @Test func markUnreadIsOptimisticAndRollsBack() async {
        let h = makeHarness(sessions: [makeSession("a")])
        await h.model.loadIfNeeded()
        await h.model.setUnread(true, for: h.model.sessions[0])
        #expect(h.model.sessions[0].unread)
        #expect(h.dashboard.calls.contains("setUnread(true,a)"))

        h.dashboard.update { $0.mutationError = DashboardError.unreachable("down") }
        await h.model.setUnread(false, for: h.model.sessions[0])
        #expect(h.model.sessions[0].unread)
        #expect(h.model.toast?.text == "Couldn't update unread state")
    }

    @Test func sessionExpiryDuringAMutationRollsBackWithoutAToast() async {
        let h = makeHarness(sessions: [makeSession("a")])
        await h.model.loadIfNeeded()
        h.dashboard.update { $0.mutationError = AuthError.sessionExpired }
        await h.model.setUnread(true, for: h.model.sessions[0])
        #expect(!h.model.sessions[0].unread)
        #expect(h.model.toast == nil)
    }

    // MARK: Gateway events

    @Test func burstsOfSessionsChangedCollapseIntoOneRefresh() async {
        let h = makeHarness(sessions: [makeSession("a")])
        await h.model.loadIfNeeded()
        h.model.start()
        #expect(h.gateway.hasEventSubscribers)

        for _ in 0..<5 { h.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged)) }
        // Events are delivered in order: once the marker is applied, all five were seen.
        h.gateway.emit(GatewayEvent(sessionID: "rt", kind: .sessionTitle(storedSessionID: "a", title: "Marker")))
        #expect(await eventually { h.model.sessions.first?.title == "Marker" })
        #expect(h.listCalls.count == 1, "nothing refetches inside the coalescing window")
        #expect(h.sleeper.pendingCount == 1)

        h.sleeper.releaseAll()
        #expect(await eventually { h.listCalls.count == 2 })

        h.gateway.emit(GatewayEvent(sessionID: "rt", kind: .sessionTitle(storedSessionID: "a", title: "Marker 2")))
        #expect(await eventually { h.model.sessions.first?.title == "Marker 2" })
        #expect(h.listCalls.count == 2, "the burst produced exactly one refetch")
        h.model.stop()
    }

    @Test func sessionTitleEventsRenameRowsLive() async {
        let h = makeHarness(sessions: [makeSession("a", title: "Old"), makeSession("b", title: "Other")])
        await h.model.loadIfNeeded()
        h.model.start()

        h.gateway.emit(GatewayEvent(sessionID: "rt", kind: .sessionTitle(storedSessionID: "a", title: "List two fruits")))
        #expect(await eventually { h.model.sessions.first { $0.id == "a" }?.title == "List two fruits" })
        #expect(h.model.sessions.first { $0.id == "b" }?.title == "Other")

        h.gateway.emit(GatewayEvent(sessionID: "rt", kind: .sessionTitle(storedSessionID: "unknown", title: "Ignored")))
        h.gateway.emit(GatewayEvent(sessionID: "rt", kind: .sessionTitle(storedSessionID: "a", title: "")))
        #expect(await eventually { h.model.sessions.first { $0.id == "a" }?.title == nil })
        h.model.stop()
    }

    @Test func reconnectingTriggersARefreshOnceTheSocketIsBack() async {
        let h = makeHarness(sessions: [makeSession("a")])
        await h.model.loadIfNeeded()
        h.model.start()

        h.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        h.gateway.setConnectionState(.connected)
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        h.sleeper.releaseAll()
        #expect(await eventually { h.listCalls.count == 2 })
        h.model.stop()
    }

    @Test func theInitialConnectedStateDoesNotRefetch() async {
        let h = makeHarness(sessions: [makeSession("a")])
        await h.model.loadIfNeeded()
        h.model.start()
        // The fake replays `.connected` to new subscribers; a marker proves it was consumed.
        h.gateway.emit(GatewayEvent(sessionID: "rt", kind: .sessionTitle(storedSessionID: "a", title: "Marker")))
        #expect(await eventually { h.model.sessions.first?.title == "Marker" })
        #expect(h.sleeper.pendingCount == 0)
        #expect(h.listCalls.count == 1)
        h.model.stop()
    }

    // MARK: Races with in-flight edits and fetches

    private struct Gated {
        let model: ChatListViewModel
        let base: FakeDashboard
        let gateway: FakeGateway
        let sleeper: ManualSleeper
    }

    private func makeGated(
        sessions: [SessionSummary], gate: AsyncGate? = nil, pinGate: AsyncGate? = nil
    ) -> Gated {
        let base = FakeDashboard()
        base.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: sessions.count)) }
        let gateway = FakeGateway()
        let sleeper = ManualSleeper()
        base.update { $0.deleteGate = gate; $0.pinGate = pinGate }
        let model = ChatListViewModel(
            dashboard: base, gateway: gateway, pins: .isolated(), sleep: sleeper.sleep, now: { testNow }, calendar: .testUTC
        )
        return Gated(model: model, base: base, gateway: gateway, sleeper: sleeper)
    }

    @Test func aRefreshThatRacesAnInFlightDeleteDoesNotResurrectTheRow() async throws {
        let gate = AsyncGate()
        let g = makeGated(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2)], gate: gate)
        await g.model.loadIfNeeded()
        let doomed = g.model.sessions[1]

        // The delete is parked in the service while a refresh (which still lists the row) lands.
        g.model.delete(doomed)
        let deletion = Task { await g.model.undoWindow.flush() }
        #expect(await eventually { gate.waiterCount == 1 })
        #expect(g.model.sessions.map(\.id) == ["a"])

        await g.model.refresh()
        #expect(g.model.sessions.map(\.id) == ["a"], "overlay keeps the optimistic removal over stale server data")

        gate.open()
        await deletion.value
        #expect(g.model.sessions.map(\.id) == ["a"])
    }

    @Test func aFailedDeleteRestoresTheRowAsTheLatestFetchSawIt() async throws {
        let gate = AsyncGate()
        let g = makeGated(sessions: [makeSession("a"), makeSession("b", title: "Before", hoursAgo: 2)], gate: gate)
        await g.model.loadIfNeeded()
        let doomed = g.model.sessions[1]

        g.model.delete(doomed)
        let deletion = Task { await g.model.undoWindow.flush() }
        #expect(await eventually { gate.waiterCount == 1 })
        // While the delete is parked, another device renames the row and a refresh lands (the row stays hidden).
        g.base.update {
            $0.sessionsResult = .success(SessionPage(
                sessions: [makeSession("a"), makeSession("b", title: "After", hoursAgo: 2)], total: 2
            ))
        }
        await g.model.refresh()
        #expect(g.model.sessions.map(\.id) == ["a"])

        g.base.update { $0.mutationError = DashboardError.unreachable("down") }
        gate.open()
        await deletion.value
        #expect(g.model.sessions.map(\.id) == ["a", "b"])
        #expect(g.model.sessions[1].title == "After", "the row comes back with the newest server data, not the old snapshot")
    }

    @Test func aFetchIssuedBeforeTheMutationFinishedCannotBringTheRowBack() async throws {
        let hold = AsyncGate()
        let g = makeGated(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2)])
        await g.model.loadIfNeeded()
        let doomed = g.model.sessions[1]

        // A refetch is issued (and sees the row), then the delete completes, then the stale answer arrives.
        g.base.update { $0.staleListGate = hold }
        let stale = Task { await g.model.refresh() }
        #expect(await eventually { hold.waiterCount == 1 })
        g.model.delete(doomed)
        await g.model.undoWindow.flush()
        #expect(g.model.sessions.map(\.id) == ["a"])

        hold.open()
        await stale.value
        #expect(g.model.sessions.map(\.id) == ["a"], "the overlay outlives the request until a newer fetch has landed")

        // Once the follow-up fetch (which started after the delete) lands, the overlay is retired.
        g.base.update { $0.sessionsResult = .success(SessionPage(sessions: [makeSession("a")], total: 1)) }
        #expect(await eventually { g.sleeper.pendingCount == 1 })
        g.sleeper.releaseAll()
        #expect(await eventually { g.base.state.withLock { $0.sessionLimits.count } == 3 })
        #expect(await eventually { g.model.sessions.map(\.id) == ["a"] })
    }

    @Test func anOlderFetchAnsweringLateIsDiscarded() async throws {
        let hold = AsyncGate()
        let g = makeGated(sessions: [makeSession("a"), makeSession("b", hoursAgo: 2)])
        await g.model.loadIfNeeded()

        g.base.update { $0.staleListGate = hold }
        let older = Task { await g.model.refresh() }
        #expect(await eventually { hold.waiterCount == 1 })

        g.base.update {
            $0.sessionsResult = .success(SessionPage(
                sessions: [makeSession("a"), makeSession("b", hoursAgo: 2), makeSession("c", hoursAgo: 3)], total: 3
            ))
        }
        await g.model.refresh()
        #expect(g.model.sessions.map(\.id) == ["a", "b", "c"])

        hold.open()
        await older.value
        #expect(g.model.sessions.map(\.id) == ["a", "b", "c"], "an answer to an older request must not overwrite newer data")
    }

    @Test func aFailedPinKeepsItAndAConcurrentUnreadChangeWithoutAToast() async throws {
        let pinGate = AsyncGate()
        let g = makeGated(sessions: [makeSession("a")], pinGate: pinGate)
        await g.model.loadIfNeeded()
        let row = g.model.sessions[0]

        let pin = Task { await g.model.togglePin(row) }
        #expect(await eventually { pinGate.waiterCount == 1 })
        #expect(g.model.sessions[0].pinned, "the local pin is visible while the server request is still parked")

        await g.model.setUnread(true, for: g.model.sessions[0])   // succeeds while the pin is still in flight
        #expect(g.model.sessions[0].unread)

        g.base.update { $0.mutationError = DashboardError.unreachable("down") }
        pinGate.open()
        await pin.value

        #expect(g.model.sessions[0].pinned, "the refused server request does not undo the pin")
        #expect(g.model.sessions[0].unread)
        #expect(g.model.toast == nil)
    }
}

// Search-only rows, pagination and time rollover; a separate extension keeps the suite under the type-length limit.
extension ChatListViewModelTests {
    // MARK: Rows that only exist in the server search result

    private func searchHarness() async -> (Harness, SessionSummary) {
        let h = makeHarness(sessions: [makeSession("a", title: "Alpha")])
        await h.model.loadIfNeeded()
        let remote = makeSession("remote", title: "Remote xylophone", hoursAgo: 24 * 100)
        h.dashboard.update { $0.searchResult = .success([remote]) }
        h.model.searchText = "xylo"
        _ = await eventually { h.sleeper.pendingCount == 1 }
        h.sleeper.releaseAll()
        _ = await eventually { h.model.visibleSessions.contains { $0.id == "remote" } }
        return (h, remote)
    }

    @Test func deletingASearchOnlyRowSendsTheRequestAndRemovesIt() async {
        let (h, remote) = await searchHarness()
        #expect(h.model.visibleSessions.map(\.id) == ["remote"])
        #expect(!h.model.sessions.contains { $0.id == "remote" }, "precondition: not in the loaded pages")

        h.model.delete(remote)
        await h.model.undoWindow.flush()
        #expect(h.dashboard.calls.contains("delete(remote)"))
        #expect(h.model.visibleSessions.isEmpty)
    }

    @Test func pinningASearchOnlyRowUpdatesIt() async {
        let (h, remote) = await searchHarness()
        await h.model.togglePin(remote)
        #expect(h.dashboard.calls.contains("setPinned(true,remote)"))
        #expect(h.model.visibleSessions.first { $0.id == "remote" }?.pinned == true)
        #expect(h.model.sections.first?.title == "Pinned")
    }

    @Test func aFailedMutationOnASearchOnlyRowRollsBackWithAToast() async {
        let (h, remote) = await searchHarness()
        h.dashboard.update { $0.mutationError = DashboardError.unreachable("down") }

        h.model.delete(remote)
        await h.model.undoWindow.flush()
        #expect(h.model.visibleSessions.map(\.id) == ["remote"], "the row is back after the failed delete")
        #expect(h.model.toast?.text == "Delete failed")

        await h.model.togglePin(remote)
        #expect(h.model.visibleSessions.first?.pinned == true, "a failed pin request never undoes the local pin")
        #expect(h.model.toast?.text == "Delete failed", "and shows nothing of its own")
    }

    @Test func renamingASearchOnlyRowKeepsItInTheResult() async {
        let (h, remote) = await searchHarness()
        await h.model.rename(remote, to: "Renamed xylophone")
        #expect(h.dashboard.calls.contains("rename(remote,Renamed xylophone)"))
        #expect(h.model.visibleSessions.first?.title == "Renamed xylophone")
    }

    // MARK: Pagination trigger follows the displayed order

    @Test func backFilledPinsAtTheTopNeverTriggerThePageLoadButTheRealBottomDoes() async {
        let recents = (0..<3).map { makeSession("r\($0)", hoursAgo: Double($0 + 1)) }
        let pins = (0..<5).map { makeSession("pin\($0)", pinned: true, hoursAgo: 24 * 400) }
        let h = makeHarness(sessions: recents + pins, total: 30, pageSize: 3)
        h.dashboard.update { $0.sessionsByOffset[3] = .success(SessionPage(sessions: [makeSession("r3", hoursAgo: 5)], total: 30)) }
        await h.model.loadIfNeeded()
        #expect(h.model.canLoadMore)

        // Pins are the last rows of `sessions` but the first rows on screen.
        for pin in pins { await appears(pin, in: h.model) }
        #expect(h.listCalls == ["listSessions(offset:0)"], "pinned rows at the top must not prefetch")

        await h.model.refresh()   // the tail of `sessions` is still all pins
        for pin in pins { await appears(pin, in: h.model) }
        #expect(!h.listCalls.contains("listSessions(offset:3)"))

        await appears(recents[2], in: h.model)
        #expect(h.listCalls.contains("listSessions(offset:3)"), "the last row on screen loads the next page")
    }

    // MARK: Time

    @Test func sectionsFollowTheTimelineDateSoTodayRollsOver() async {
        let h = makeHarness(sessions: [makeSession("a", hoursAgo: 1)])
        await h.model.loadIfNeeded()
        #expect(h.model.sections(now: testNow).map(\.title) == ["Today"])
        #expect(h.model.sections(now: testNow.addingTimeInterval(24 * 3_600)).map(\.title) == ["Yesterday"])
    }
}

struct SearchHighlightTests {
    private func marked(_ text: String, _ query: String) -> [String] {
        ChatListViewModel.highlightRanges(in: text, query: query).map { String(text[$0]) }
    }

    @Test func marksEveryMatchIgnoringCaseAndDiacritics() {
        #expect(marked("Café cafe CAFÉ", "cafe") == ["Café", "cafe", "CAFÉ"])
        #expect(marked("Plan the trip", "  TRIP ") == ["trip"])
        #expect(marked("nothing", "zzz").isEmpty)
        #expect(marked("anything", "  ").isEmpty)
    }

    @Test func statusCountsChatsAndAgents() {
        var other = makeSession("2")
        other.profile = "research"
        let rows = [makeSession("1"), other]
        #expect(ChatListViewModel.searchStatus(rows: rows, searching: false) == "2 chats · 2 agents")
        #expect(ChatListViewModel.searchStatus(rows: [rows[0]], searching: true) == "1 chat · 1 agent · searching…")
    }
}
