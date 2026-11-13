import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// When a chat counts as read (`ChatViewModel+ReadMark`): the Chats list's dot is the server's `unread` flag, and only a write of
/// the read mark puts it out. The chat writes it when its newest message has been in front of the reader.
@MainActor
@Suite("ChatViewModel – read mark")
struct ChatReadMarkTests {
    private let target = ChatTarget.session(Fixture.summary(id: "s1"))
    private let key = SessionKey(id: "s1", profile: nil)
    private let another = RawMessage(
        rowID: 3, role: .user, content: "sent from Desktop", timestamp: Date(timeIntervalSince1970: 3)
    )

    /// A chat that is open and attached; `listed` is what the Chats list says of it (`nil`: not loaded).
    private func opened(
        listed: Bool? = true, sleep: @escaping Sleep = { _ in }, history: [RawMessage] = Fixture.history()
    ) async -> ChatHarness {
        let harness = ChatHarness(target: target, history: history, listedUnread: listed, sleep: sleep)
        await harness.start()
        return harness
    }

    /// The reader has the end in front of them, and the read that follows has been decided (made, or found unnecessary).
    private func reachEnd(_ harness: ChatHarness) async {
        harness.model.endSignal(.visible)
        _ = await eventually { harness.model.readMark.watcher == nil }
        await drainMainActor()
    }

    @Test("a chat opened at its end is read once the server's copy is on screen, and the list's dot goes out with it")
    func openedAtItsEnd() async {
        let rows = Fixture.history()
        let gate = AsyncGate()
        let harness = ChatHarness(
            target: target, history: rows, cached: rows,
            configure: { dashboard, _ in dashboard.update { $0.messagesGate = gate } }, listedUnread: true
        )
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { gate.waiterCount == 1 })

        harness.model.endSignal(.visible)
        await drainMainActor()
        #expect(harness.readMarks.keys.isEmpty, "the cached copy may lack what another client wrote since: it is not the newest message")
        #expect(harness.readMarks.row?.unread == true)

        gate.open()
        #expect(await eventually { harness.readMarks.keys == [key] })
        #expect(harness.readMarks.row?.unread == false)
    }

    @Test("a chat reopened in the middle stays unread, with the dot on its jump button, until the reader gets to the end")
    func reopenedInTheMiddle() async {
        func rows(_ range: ClosedRange<Int>) -> [RawMessage] {
            range.map { index in
                RawMessage(
                    rowID: index, role: index.isMultiple(of: 2) ? .assistant : .user, content: "row \(index)",
                    timestamp: Date(timeIntervalSince1970: Double(index))
                )
            }
        }
        let cached = rows(1...10)
        let grown = rows(1...14)
        let positions = TranscriptPositionStore()
        let saved = TranscriptPosition(anchors: [.init(id: "row-3", offset: -10)], lastID: "row-10#0")
        positions.save(saved, for: TranscriptPositionStore.key(key))
        let harness = ChatHarness(target: target, history: grown, cached: cached, positions: positions, listedUnread: true)
        await harness.start()
        defer { harness.stop() }
        #expect(await eventually { harness.model.unreadBelow })
        await drainMainActor()
        #expect(harness.readMarks.keys.isEmpty && harness.readMarks.row?.unread == true, "nothing below was on screen")

        harness.model.endSignal(.visible)
        #expect(await eventually { harness.readMarks.keys == [key] })
        #expect(harness.model.unreadBelow, "the dot is the jump button's: the transcript takes it away when the end is reached")
        #expect(harness.readMarks.row?.unread == false)
    }

    @Test("a chat that is read and unchanged is not written again, and neither is one whose title or metadata moved")
    func nothingNewIsNotWritten() async {
        let harness = await opened(listed: false)
        defer { harness.stop() }
        await reachEnd(harness)
        #expect(harness.readMarks.keys.isEmpty, "opening a read chat costs no request")

        // The store moved (a rename, a pin, a heartbeat) but holds no new message.
        harness.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))
        #expect(await harness.waitForRecentMessages())
        harness.model.endSignal(.hidden)
        await reachEnd(harness)
        harness.model.endSignal(.left)
        await drainMainActor()
        #expect(harness.readMarks.keys.isEmpty)

        // The same look at the end writes as soon as the list says unread: the quiet above was a decision, not a dead path.
        harness.readMarks.row?.unread = true
        harness.model.endSignal(.visible)
        #expect(await eventually { harness.readMarks.keys == [key] })
    }

    @Test("a message another client sends while the end is in front of the reader is read too: it never lights the list")
    func anotherClientWhileAtTheEnd() async {
        let harness = await opened(listed: false)
        defer { harness.stop() }
        await reachEnd(harness)
        #expect(harness.readMarks.keys.isEmpty)

        let rows = Fixture.history() + [another]
        harness.dashboard.update { $0.recentMessagesResult = .success(rows); $0.messagesResult = .success(rows) }
        harness.readMarks.row = SessionSummary(id: "s1", unread: true)   // the server's flag lights as the message is stored
        harness.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))

        #expect(await eventually { harness.model.transcript.userTexts.contains("sent from Desktop") })
        #expect(await eventually { harness.readMarks.keys == [key] })
        #expect(harness.readMarks.row?.unread == false)
    }

    @Test("a message that arrives while the reader is up in the chat stays unread, and leaving does not read it")
    func anotherClientWhileAway() async {
        let harness = await opened(listed: false)
        defer { harness.stop() }
        await reachEnd(harness)
        harness.model.endSignal(.hidden)   // scrolled up

        let rows = Fixture.history() + [another]
        harness.dashboard.update { $0.recentMessagesResult = .success(rows); $0.messagesResult = .success(rows) }
        harness.readMarks.row = SessionSummary(id: "s1", unread: true)
        harness.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))
        #expect(await eventually { harness.model.transcript.userTexts.contains("sent from Desktop") })

        harness.model.endSignal(.left)
        await drainMainActor()
        #expect(harness.readMarks.keys.isEmpty && harness.readMarks.row?.unread == true)

        harness.model.endSignal(.visible)   // back at the end
        #expect(await eventually { harness.readMarks.keys == [key] })
    }

    @Test("the reader must stay a moment: a transcript that keeps changing is read when it is still, not before")
    func waitsUntilStill() async {
        let sleeper = ManualSleeper()
        let harness = await opened(sleep: sleeper.sleep)
        defer { harness.stop() }
        let dwells = { sleeper.requestedDurations.filter { $0 == ChatViewModel.readDwell }.count }

        harness.model.endSignal(.visible)
        #expect(await eventually { dwells() == 1 })
        harness.model.transcriptDidChange()   // a streamed batch
        sleeper.releaseAll()
        #expect(await eventually { dwells() == 2 }, "it changed meanwhile: the wait starts again")
        #expect(harness.readMarks.keys.isEmpty)

        sleeper.releaseAll()
        #expect(await eventually { harness.readMarks.keys == [key] })
    }

    @Test("scrolling away before the moment is over reads nothing")
    func scrollingAwayCancels() async {
        let sleeper = ManualSleeper()
        let harness = await opened(sleep: sleeper.sleep)
        defer { harness.stop() }
        harness.model.endSignal(.visible)
        #expect(await eventually { sleeper.requestedDurations.contains(ChatViewModel.readDwell) })
        harness.model.endSignal(.hidden)
        sleeper.releaseAll()
        await drainMainActor()
        #expect(harness.readMarks.keys.isEmpty)
    }

    @Test("leaving the screen with the end in front of the reader reads at once, without waiting for the moment")
    func leavingReadsAtOnce() async {
        let sleeper = ManualSleeper()
        let harness = await opened(sleep: sleeper.sleep)
        defer { harness.stop() }
        harness.model.endSignal(.visible)
        #expect(await eventually { sleeper.requestedDurations.contains(ChatViewModel.readDwell) })
        #expect(harness.readMarks.keys.isEmpty)

        harness.model.endSignal(.left)
        #expect(await eventually { harness.readMarks.keys == [key] })
        #expect(harness.readMarks.row?.unread == false)
    }

    @Test("a read the server refused is tried again at the next look at the end")
    func failedReadIsRetried() async {
        let harness = await opened()
        defer { harness.stop() }
        harness.readMarks.succeeds = false
        await reachEnd(harness)
        #expect(harness.readMarks.keys == [key] && harness.readMarks.row?.unread == true, "the dot is back")

        harness.readMarks.succeeds = true
        harness.model.endSignal(.hidden)
        await reachEnd(harness)
        #expect(harness.readMarks.keys == [key, key] && harness.readMarks.row?.unread == false)
    }

    @Test("a chat the list has not loaded is read on the server once, and again only when the transcript changed")
    func unlistedChat() async {
        let harness = await opened(listed: nil)
        defer { harness.stop() }
        await reachEnd(harness)
        #expect(harness.readMarks.keys == [key])

        harness.model.endSignal(.hidden)
        await reachEnd(harness)
        #expect(harness.readMarks.keys == [key], "the same transcript: nothing to tell the server")
    }

    @Test("a chat opened in the background of the app, or covered, reads nothing")
    func nothingWhileUnseen() async {
        let harness = await opened()
        defer { harness.stop() }
        // The transcript tells `.left` while the app is away and nothing else: no end is in front of the reader.
        harness.model.endSignal(.left)
        harness.model.transcriptDidChange()
        await drainMainActor()
        #expect(harness.readMarks.keys.isEmpty)
    }
}

extension ChatHarness {
    /// The stored tail another client's message is read from was asked for.
    func waitForRecentMessages() async -> Bool {
        await eventually { dashboard.calls.contains("recentMessages(s1)") }
    }
}
