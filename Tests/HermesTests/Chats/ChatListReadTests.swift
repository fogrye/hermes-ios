import Foundation
import HermesCore
import Testing
@testable import Hermes

/// A chat that was read in its screen loses its dot in the list at once and the server's read mark moves
/// (`ChatListViewModel.markRead`, called by `ChatViewModel+ReadMark`).
@MainActor
struct ChatListReadTests {
    private func makeModel(_ sessions: [SessionSummary]) -> (model: ChatListViewModel, dashboard: FakeDashboard) {
        let dashboard = FakeDashboard()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: sessions.count)) }
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: FakeGateway(), pins: .isolated(), sleep: ManualSleeper().sleep, now: { testNow },
            calendar: .testUTC
        )
        return (model, dashboard)
    }

    @Test func aChatThatWasReadLosesItsDotAtOnceAndTheServerHearsOfIt() async {
        let (model, dashboard) = makeModel([makeSession("a", unread: true), makeSession("b", unread: true)])
        await model.loadIfNeeded()

        let taken = await model.markRead(SessionKey(id: "a", profile: nil))

        #expect(taken)
        #expect(model.sessions.map(\.unread) == [false, true], "only that chat is read")
        #expect(dashboard.calls.contains("setUnread(false,a)") && !dashboard.calls.contains("setUnread(false,b)"))
        #expect(model.toast == nil)
    }

    @Test func aReadTheServerRefusedPutsTheDotBackWithoutAToast() async {
        let (model, dashboard) = makeModel([makeSession("a", unread: true)])
        await model.loadIfNeeded()
        dashboard.update { $0.mutationError = DashboardError.unreachable("down") }

        let taken = await model.markRead(SessionKey(id: "a", profile: nil))

        #expect(!taken)
        #expect(model.sessions[0].unread)
        #expect(model.toast == nil, "nothing the reader asked for: the chat tries again")
    }

    @Test func aChatTheListHasNotLoadedIsReadOnTheServerToo() async {
        let (model, dashboard) = makeModel([makeSession("a")])
        await model.loadIfNeeded()

        let taken = await model.markRead(SessionKey(id: "elsewhere", profile: nil))

        #expect(taken)
        #expect(dashboard.calls.contains("setUnread(false,elsewhere)"))
        #expect(model.sessions.map(\.id) == ["a"])
    }
}
