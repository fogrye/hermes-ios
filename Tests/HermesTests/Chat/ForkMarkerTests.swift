import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// A branched chat is recognisable: the chat names its parent (and opens it), and the chat list row says "Forked from …".
@MainActor
struct ForkMarkerTests {
    private let parent = SessionSummary(id: "p", title: "Trip plan")
    private let child = SessionSummary(id: "c", title: "Trip plan (branch)", forkParentID: "p")

    @Test("a chat opened from a fork row names its parent, with the title the chat list knows")
    func namesTheParent() {
        let parent = parent
        let h = ChatHarness(target: .session(child), knownSession: { $0.id == "p" ? parent : nil })
        let fork = h.model.forkParent
        #expect(fork?.summary == parent, "a tap opens the list's own row of the parent")
        #expect(fork?.title == "Trip plan")
        #expect(fork?.text == "Forked from Trip plan")
    }

    @Test("a parent the list has not loaded still opens, under a generic name")
    func unknownParent() {
        let h = ChatHarness(target: .session(child))
        let fork = h.model.forkParent
        #expect(fork?.summary.id == "p")
        #expect(fork?.title == nil)
        #expect(fork?.text == "Forked from another chat")
    }

    @Test("an ordinary chat, a new chat and a /new reset show no marker")
    func ordinaryChats() {
        #expect(ChatHarness(target: .session(parent)).model.forkParent == nil)
        #expect(ChatHarness(target: .newChat(profile: nil)).model.forkParent == nil)
    }

    @Test("a chat opened without its row (a deep link) learns the parent from the loaded list")
    func learnsFromTheList() {
        let bare = SessionSummary(id: "c")
        let child = child
        let parent = parent
        let h = ChatHarness(target: .session(bare), knownSession: { key in
            switch key.id {
            case "c": child
            case "p": parent
            default: nil
            }
        })
        #expect(h.model.forkParent?.text == "Forked from Trip plan")
    }

    @Test("the parent is looked up in the agent's own store: ids are only unique within one profile")
    func profileScopedLookup() {
        let scoutChild = SessionSummary(id: "c", title: "Branch", profile: "scout", forkParentID: "p")
        let scoutParent = SessionSummary(id: "p", title: "Scout parent", profile: "scout")
        let defaultParent = SessionSummary(id: "p", title: "Default parent")
        let h = ChatHarness(target: .session(scoutChild), knownSession: { key in
            key == SessionKey(id: "p", profile: "scout") ? scoutParent : key == SessionKey(id: "p", profile: nil) ? defaultParent : nil
        })
        #expect(h.model.forkParent?.title == "Scout parent")
        #expect(h.model.forkParent?.summary.profile == "scout")
    }

    @Test("the chat list row of a fork names the parent's title when its parent is loaded")
    func listRowTitles() async {
        let dashboard = FakeDashboard()
        let rows = [
            makeSession("p", title: "Trip plan"),
            SessionSummary(id: "c", title: "Branch", lastActive: testNow, forkParentID: "p"),
            SessionSummary(id: "orphan", title: "Orphan branch", lastActive: testNow, forkParentID: "gone"),
        ]
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: rows, total: rows.count)) }
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: FakeGateway(), pins: .isolated(), sleep: { _ in }, now: { testNow }, calendar: .testUTC
        )
        await model.loadIfNeeded()
        #expect(model.forkParentTitles() == [SessionKey(id: "c", profile: nil): "Trip plan"])
        #expect(model.knownSession(SessionKey(id: "c", profile: nil))?.forkParentID == "p")
        #expect(model.knownSession(SessionKey(id: "nope", profile: nil)) == nil)
    }

    @Test("a row says what it is: a branch glyph line only for forks")
    func rowText() {
        let fork = SessionRow(session: child, now: testNow, forkParentTitle: "Trip plan")
        let orphan = SessionRow(session: child, now: testNow)
        #expect(fork != orphan, "the parent's title is part of what the row draws")
        #expect(fork == SessionRow(session: child, now: testNow, forkParentTitle: "Trip plan"))
    }
}
