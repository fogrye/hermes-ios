import Foundation
import HermesChat
import HermesCore
import Observation
import Testing
@testable import Hermes

/// What another device does to a chat that is open here: answers its question, edits it, renames it.
@MainActor
@Suite("ChatViewModel – cross device")
struct ChatCrossDeviceTests {
    private let edited = [
        RawMessage(rowID: 7, role: .user, content: "edited", timestamp: Date(timeIntervalSince1970: 50)),
        RawMessage(rowID: 8, role: .assistant, content: "new reply", timestamp: Date(timeIntervalSince1970: 51)),
    ]

    @Test("a card answered on another device settles when the turn moves on, and says so")
    func approvalAnsweredElsewhere() async {
        let approval = ServerRequest.approval(Fixture.approval(id: "srq-a", session: "rt-s1"))
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeOpenRequests = [approval] }
        }
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.transcript.pendingRequests.map(\.id) == ["srq-a"])
        #expect(harness.model.composer.isAwaitingRequest)
        #expect(harness.context.awaitingInput.isAwaiting("s1"))

        // The other device answers: the server sends no event for that, its resume no longer lists the card, the turn goes on.
        harness.gateway.update { $0.resumeOpenRequests = [] }
        harness.emit(.toolComplete(ToolCompletion(toolID: "t1", name: "terminal")), runtimeID: "rt-s1")

        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
        #expect(!harness.model.composer.isAwaitingRequest)
        #expect(await eventually { !harness.context.awaitingInput.isAwaiting("s1") })
        #expect(await eventually { harness.model.answered.map(\.text) == [ChatViewModel.answeredElsewhere] })
    }

    @Test("a card the server still waits for stays when the turn moves on")
    func stillOpenStays() async {
        let approval = ServerRequest.approval(Fixture.approval(id: "srq-a", session: "rt-s1"))
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeOpenRequests = [approval] }
        }
        await harness.start()
        defer { harness.stop() }
        harness.emit(.messageDelta(text: "still going", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.gateway.calls.filter { $0.hasPrefix("resume(") }.count >= 2 })
        await drainMainActor()
        #expect(harness.model.transcript.pendingRequests.map(\.id) == ["srq-a"])
        #expect(harness.model.answered.isEmpty)
    }

    @Test("an edit made on another device replaces the transcript once its turn ends, instead of splicing into the old one")
    func editedElsewhere() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        harness.dashboard.update { $0.recentMessagesResult = .success(edited); $0.messagesResult = .success(edited) }

        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "new reply", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        harness.emit(
            .messageComplete(MessageCompletion(text: "new reply", status: .complete, finalAssistantRowID: 8)), runtimeID: "rt-s1"
        )

        #expect(await eventually { harness.model.transcript.userTexts == ["edited"] })
        #expect(harness.model.transcript.items.first?.id == "row-7")
    }

    @Test("a truncation on another device with nothing running reloads on sessions.changed")
    func truncatedElsewhere() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        harness.dashboard.update { $0.recentMessagesResult = .success(edited); $0.messagesResult = .success(edited) }

        harness.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))

        #expect(await eventually { harness.model.transcript.userTexts == ["edited"] })
    }

    @Test("a rename made on another device reaches the header through the list's row, and one made here is not taken back")
    func renamedElsewhere() async {
        let row = ListRow(title: "List two fruits")
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), knownSession: { key in
            _ = row.revision
            return SessionSummary(id: key.id, title: row.title, profile: nil)
        })
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.title == "List two fruits")

        row.title = "Renamed elsewhere"
        #expect(await eventually { harness.model.title == "Renamed elsewhere" })

        // A rename made here: the list still holds the old title until its refetch; an unrelated change of the list keeps ours.
        await harness.model.rename(to: "Renamed here")
        row.touch()
        await drainMainActor()
        #expect(harness.model.title == "Renamed here")

        row.title = nil
        #expect(await eventually { harness.model.title == harness.model.untitled })
    }
}

@MainActor
@Observable
private final class ListRow {
    var title: String?
    var revision = 0

    init(title: String?) { self.title = title }

    func touch() { revision += 1 }
}
