import Foundation
import HermesCore
import Testing
@testable import HermesChat

/// The running turn's timers (the chat header, the status line, the Live Activity) all count from `turnStartedAt`. Where it
/// comes from, best first: the gateway's `turn_started_at`, the time of the user message the turn answers, the moment the
/// turn was first seen running.
@Suite("ChatTranscript – where a running turn's start comes from")
struct TurnStartTests {
    /// The turn's real start; everything else is measured from here.
    private let started = Date(timeIntervalSince1970: 3_000_000)
    private var now: Date { started.addingTimeInterval(40) }

    private func row(_ id: Int, _ role: RawMessage.Role, _ text: String, at seconds: Double, kind: String? = nil) -> RawMessage {
        RawMessage(
            rowID: id, role: role, content: text, toolCalls: [], toolCallID: nil, toolName: nil,
            timestamp: started.addingTimeInterval(seconds), reasoning: nil, displayKind: kind
        )
    }

    /// The stored chat of a turn in flight: an earlier exchange, then the prompt the turn answers (stored at submit).
    private var midTurn: [RawMessage] {
        [
            row(1, .user, "first", at: -600),
            row(2, .assistant, "done", at: -590),
            row(3, .user, "slow work please", at: 0),
        ]
    }

    private func start(_ id: String = "t", seq: Int) -> GatewayEvent {
        GatewayEvent(sessionID: "s", seq: seq, kind: .messageStart(turnID: id))
    }

    // MARK: Reopening a chat mid-turn

    @Test("the gateway's turn_started_at wins over the time the chat was opened and over the stored message")
    func serverStartWins() {
        var transcript = ChatTranscript(history: midTurn)
        transcript.setRunning(true, at: now, serverStart: started.addingTimeInterval(-2))
        #expect(transcript.isRunning)
        #expect(transcript.turnStartedAt == started.addingTimeInterval(-2))
        #expect(transcript.turnStartSource == .server)
    }

    @Test("a server without turn_started_at: the time of the stored message the turn answers")
    func storedMessageIsTheFallback() {
        var transcript = ChatTranscript(history: midTurn)
        transcript.setRunning(true, at: now)
        #expect(transcript.turnStartedAt == started)
        #expect(transcript.turnStartSource == .userMessage)
    }

    @Test("no start and no message: the moment the turn was found running")
    func openingTimeIsTheLastResort() {
        var transcript = ChatTranscript()
        transcript.setRunning(true, at: now)
        #expect(transcript.turnStartedAt == now)
        #expect(transcript.turnStartSource == .firstEvent)
    }

    @Test("the fallback skips steers, messages held for the next turn and rows too old to be this turn's")
    func fallbackSkipsWhatIsNotTheTurnsOwnMessage() {
        var steered = ChatTranscript(history: midTurn + [row(4, .user, "use banana instead", at: 20, kind: "steer")])
        steered.setRunning(true, at: now)
        #expect(steered.turnStartedAt == started, "a steer is taken in mid-turn; it does not begin the turn")

        var held = ChatTranscript(history: midTurn)
        held.appendLocalUserMessage(id: "local-1", text: "next", attachments: [], at: started.addingTimeInterval(30))
        held.updateDelivery(of: "local-1", to: .queued)
        held.setRunning(true, at: now)
        #expect(held.turnStartedAt == started, "a message held for the next turn is not the one running")

        var old = ChatTranscript(history: [row(1, .user, "yesterday", at: -90_000)])
        old.setRunning(true, at: now)
        #expect(old.turnStartedAt == now, "a turn with no message of its own does not count from a day-old row")

        var replied = ChatTranscript(history: [row(1, .user, "first", at: -600), row(2, .assistant, "done", at: -590)])
        replied.setRunning(true, at: now)
        #expect(replied.turnStartedAt == now, "a chat that ends with a finished reply has no message of this turn in it")
    }

    @Test("a turn already counted keeps its clock when found running again; only the server moves it")
    func foundAgain() {
        var transcript = ChatTranscript(history: midTurn)
        transcript.setRunning(true, at: now, serverStart: started.addingTimeInterval(-1))
        // A reconnect re-attaches a minute later: no server start this time, the stored message must not move it.
        transcript.setRunning(true, at: now.addingTimeInterval(60))
        #expect(transcript.turnStartedAt == started.addingTimeInterval(-1))
        transcript.setRunning(true, at: now.addingTimeInterval(61), serverStart: started.addingTimeInterval(-3))
        #expect(transcript.turnStartedAt == started.addingTimeInterval(-3))
    }

    @Test("a start in the future (the server's clock is ahead) never shows a negative age")
    func futureStartIsNow() {
        var transcript = ChatTranscript(history: midTurn)
        transcript.setRunning(true, at: now, serverStart: now.addingTimeInterval(5))
        #expect(transcript.turnStartedAt == now)
    }

    @Test("the saved chat carries no turn state: a transcript made from the cache is idle with no start")
    func cacheHoldsNoStart() {
        let cached = ChatTranscript(history: ProjectedHistory(rows: midTurn))
        #expect(!cached.isRunning)
        #expect(cached.turnStartedAt == nil)
        #expect(cached.turnStartSource == nil)
        // The cached items survive a round trip through the cache's own coding; the turn's clock is not among them.
        let decoded = try? JSONDecoder().decode([TranscriptItem].self, from: JSONEncoder().encode(cached.items))
        #expect(decoded == cached.items)
        var reopened = ChatTranscript(history: ProjectedHistory(rows: midTurn))
        reopened.setRunning(true, at: now, serverStart: started)
        #expect(reopened.turnStartedAt == started, "the resume that follows the cached first frame names the start")
    }

    @Test("the turn's end clears the start, so the next turn never counts from this one")
    func endClearsTheStart() {
        var transcript = ChatTranscript(history: [row(1, .user, "first", at: -600), row(2, .assistant, "done", at: -590)])
        transcript.setRunning(true, at: now, serverStart: started)
        transcript.setRunning(false, at: now.addingTimeInterval(5))
        #expect(transcript.turnStartedAt == nil)
        #expect(transcript.turnStartSource == nil)
        transcript.setRunning(true, at: now.addingTimeInterval(100))
        #expect(transcript.turnStartedAt == now.addingTimeInterval(100), "no stale server start leaks into the next turn")
    }

    // MARK: A turn another client started

    @Test("a foreign turn counts from the first event, then from the stored message, then from the gateway")
    func foreignTurnFallbackOrder() {
        var transcript = ChatTranscript(history: [row(1, .user, "first", at: -600), row(2, .assistant, "done", at: -590)])
        transcript.apply(start(seq: 1), at: now)
        #expect(transcript.turnStartedAt == now, "the first event is all there is at first")
        #expect(transcript.turnStartSource == .firstEvent)

        let history = ProjectedHistory(rows: [
            row(1, .user, "first", at: -600), row(2, .assistant, "done", at: -590), row(3, .user, "slow work please", at: 0),
        ])
        #expect(transcript.adoptStoredUserMessages(from: history, at: now) == .adopted)
        #expect(transcript.turnStartedAt == started, "the message the gateway stored at submit is the better start")
        #expect(transcript.turnStartSource == .userMessage)

        transcript.apply(
            GatewayEvent(
                sessionID: "s", seq: 2,
                kind: .sessionInfo(model: "m", provider: nil, running: true, turnStartedAt: started.addingTimeInterval(-1.5))
            ),
            at: now.addingTimeInterval(1)
        )
        #expect(transcript.turnStartedAt == started.addingTimeInterval(-1.5))
        #expect(transcript.turnStartSource == .server)

        // A weaker source never takes the start back.
        #expect(transcript.adoptStoredUserMessages(from: history, at: now) == .upToDate)
        transcript.anchorTurnStart(now, source: .userMessage, now: now)
        #expect(transcript.turnStartedAt == started.addingTimeInterval(-1.5))
    }

    @Test("a stored message dated after the first event (a clock a little ahead) never moves a live start later")
    func storedMessageNeverMovesLaterThanWhatWasSeen() {
        var transcript = ChatTranscript(history: [row(1, .user, "first", at: -600), row(2, .assistant, "done", at: -590)])
        transcript.apply(start(seq: 1), at: now)
        transcript.anchorTurnStart(now.addingTimeInterval(3), source: .userMessage, now: now.addingTimeInterval(4))
        #expect(transcript.turnStartedAt == now)
    }

    @Test("session.info while nothing runs here neither starts a turn nor sets a start")
    func infoDoesNotStartATurn() {
        var transcript = ChatTranscript(history: midTurn)
        transcript.apply(
            GatewayEvent(sessionID: "s", seq: 1, kind: .sessionInfo(model: "m", provider: nil, running: true, turnStartedAt: started)),
            at: now
        )
        #expect(!transcript.isRunning)
        #expect(transcript.turnStartedAt == nil)
    }

    // MARK: A message this device sent

    @Test("the turn a sent message starts counts from the message's own time, as the status line already does")
    func sentMessageStartsTheClock() {
        var transcript = ChatTranscript(history: [row(1, .user, "first", at: -600), row(2, .assistant, "done", at: -590)])
        transcript.appendLocalUserMessage(id: "local-1", text: "go", attachments: [], at: started)
        transcript.apply(start(seq: 1), at: started.addingTimeInterval(1.2))
        #expect(transcript.turnStartedAt == started)
        #expect(transcript.turnStartSource == .userMessage)
    }

    @Test("a turn that begins after a reply, with no message of its own in front of it, counts from its first event")
    func announcedTurnWithoutMessage() {
        var transcript = ChatTranscript(history: [row(1, .user, "first", at: -600), row(2, .assistant, "done", at: -590)])
        transcript.apply(start(seq: 1), at: now)
        #expect(transcript.turnStartedAt == now)

        // An old unanswered message is not what a turn that begins now is about.
        var unanswered = ChatTranscript(history: [row(1, .user, "first", at: -4000)])
        unanswered.apply(start(seq: 1), at: now)
        #expect(unanswered.turnStartedAt == now)
    }
}
