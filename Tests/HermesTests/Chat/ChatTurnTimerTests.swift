import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// The timers of a running turn (the chat header's "working m:ss", the status line's "Thinking 0s") count from one clock: the
/// turn's own start, never from the moment a screen was made. A chat that is closed and opened again, relaunched from its saved
/// copy or opened on a turn another client started shows the time the turn has really run.
@MainActor
@Suite("ChatViewModel – the running turn's timer")
struct ChatTurnTimerTests {
    /// When the turn really began, 40 s ago.
    private let began = Date().addingTimeInterval(-40)

    /// An earlier exchange, then the prompt the turn in flight answers (the gateway stores it at submit).
    private func rows(prompt: Date? = nil) -> [RawMessage] {
        let sent = prompt ?? began
        return [
            RawMessage(rowID: 1, role: .user, content: "first", timestamp: sent.addingTimeInterval(-600)),
            RawMessage(rowID: 2, role: .assistant, content: "done", timestamp: sent.addingTimeInterval(-590)),
            RawMessage(rowID: 3, role: .user, content: "slow work please", timestamp: sent),
        ]
    }

    private func midTurn(
        target: ChatTarget = .session(Fixture.summary()), server: Date?, history: [RawMessage]? = nil, cached: [RawMessage]? = nil
    ) -> ChatHarness {
        ChatHarness(target: target, history: history ?? rows(), cached: cached) { _, gateway in
            gateway.update {
                $0.resumeRunning = true
                $0.resumeTurnStartedAt = server
            }
        }
    }

    private func counted(_ model: ChatViewModel, from start: Date, sourceLine: SourceLocation = #_sourceLocation) {
        #expect(model.statusStartedAt == start, "the status line counts from the turn's start", sourceLocation: sourceLine)
        #expect(model.composer.turnStartedAt == start, "the header counts from the same start", sourceLocation: sourceLine)
    }

    // MARK: Reopening

    @Test("closing a chat mid-turn and opening it again continues the timer, in the header and the status line")
    func reopenContinues() async {
        let first = midTurn(server: began)
        await first.start()
        counted(first.model, from: began)
        first.stop()

        // The screen was popped and pushed again: a new view model, none of the old one's state.
        let second = midTurn(server: began)
        #expect(second.model.statusStartedAt == nil, "nothing is known before the resume answers, and nothing is invented")
        await second.start()
        defer { second.stop() }
        counted(second.model, from: began)
        #expect(Date().timeIntervalSince(began) >= 40, "the timer reads what the turn has run, not 0")
    }

    @Test("a chat relaunched from its saved copy shows no start of its own; the resume names it")
    func relaunchFromTheCache() async {
        let harness = midTurn(server: began, cached: rows())
        #expect(!harness.model.transcript.items.isEmpty, "the saved copy is on screen in the first frame")
        #expect(!harness.model.isRunning)
        #expect(harness.model.statusStartedAt == nil, "the saved copy restores no start")
        #expect(harness.model.composer.turnStartedAt == nil)
        await harness.start()
        defer { harness.stop() }
        // A chat opened from the saved copy is ready at once: the attach that follows brings the running turn.
        #expect(await eventually { harness.model.isRunning })
        counted(harness.model, from: began)
        #expect(harness.model.transcript.turnStartSource == .server)
    }

    @Test("a re-attach after a dropped socket keeps the clock, and a turn that ended meanwhile clears it")
    func reattach() async {
        let harness = midTurn(server: began)
        await harness.start()
        defer { harness.stop() }
        await harness.model.attach()
        counted(harness.model, from: began)

        harness.gateway.update { $0.resumeRunning = false }
        await harness.model.attach()
        #expect(!harness.model.isRunning)
        #expect(harness.model.statusStartedAt == nil)
        #expect(harness.model.composer.turnStartedAt == nil)
    }

    @Test("a Bot Chat opened mid-turn counts from the turn's start in its header too")
    func botChat() async {
        let harness = midTurn(target: .bot(Fixture.bot(canonical: "canon-1")), server: began)
        await harness.start()
        defer { harness.stop() }
        counted(harness.model, from: began)
    }

    // MARK: Fallback order

    @Test("the start comes from the gateway, else from the stored message the turn answers, else from when it was found")
    func fallbackOrder() async {
        // 1. The gateway names it: it wins over the stored message.
        let server = began.addingTimeInterval(-3)
        let named = midTurn(server: server)
        await named.start()
        counted(named.model, from: server)
        named.stop()

        // 2. A gateway that does not send it: the time of the message the turn answers.
        let stored = midTurn(server: nil)
        await stored.start()
        counted(stored.model, from: began)
        #expect(stored.model.transcript.turnStartSource == .userMessage)
        stored.stop()

        // 3. No message to go by either: the moment the chat found the turn running.
        let bare = midTurn(server: nil, history: [])
        await bare.start()
        defer { bare.stop() }
        let found = bare.model.statusStartedAt
        #expect(found != nil && abs(Date().timeIntervalSince(found ?? .distantPast)) < 5)
        #expect(bare.model.composer.turnStartedAt == found)
        #expect(bare.model.transcript.turnStartSource == .firstEvent)
    }

    // MARK: Another client's turn

    @Test("a turn another client starts while the chat is open counts from its message, then from the gateway's start")
    func foreignTurn() async {
        let idle = Date().addingTimeInterval(-3_000)
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Array(rows(prompt: idle).prefix(2)))
        await harness.start()
        defer { harness.stop() }
        harness.dashboard.update { $0.recentMessagesResult = .success(rows(prompt: began)) }

        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        // The first event is all there is at first; the stored message lands a moment later and is the better start.
        #expect(await eventually { harness.model.transcript.turnStartSource == .userMessage })
        counted(harness.model, from: began)

        let info = GatewayEvent.Kind.sessionInfo(model: "m", provider: nil, running: true, turnStartedAt: began.addingTimeInterval(-2))
        harness.emit(info, runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.turnStartSource == .server })
        counted(harness.model, from: began.addingTimeInterval(-2))
    }

    @Test("a turn that ends clears both timers, and the next turn starts a new count")
    func nextTurn() async {
        let harness = midTurn(server: began)
        await harness.start()
        defer { harness.stop() }
        harness.emit(
            .messageComplete(MessageCompletion(text: "done", status: .complete)), runtimeID: "rt-s1"
        )
        #expect(await eventually { !harness.model.isRunning })
        #expect(harness.model.statusStartedAt == nil)
        #expect(harness.model.composer.turnStartedAt == nil)

        harness.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.isRunning })
        let second = harness.model.statusStartedAt
        #expect(second != nil && second != began && Date().timeIntervalSince(second ?? .distantPast) < 5)
    }

    // MARK: A message this device sent

    @Test("a message sent here: the status line and the header count from the message's own time, before and after the turn is announced")
    func ownSend() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let gate = AsyncGate()
        harness.gateway.update { $0.submitGate = gate }
        harness.model.composer.draft = "mine"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        let sentAt = harness.model.statusStartedAt
        #expect(sentAt != nil, "the status line goes out with the message")
        #expect(sentAt == harness.model.transcript.lastUser?.timestamp)

        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.isRunning })
        #expect(harness.model.statusStartedAt == sentAt, "the announced turn does not step the timer back")
        #expect(harness.model.composer.turnStartedAt == sentAt)
        gate.open()
    }
}
