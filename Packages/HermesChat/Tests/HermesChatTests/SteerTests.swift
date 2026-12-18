import Foundation
import HermesCore
import Testing
@testable import HermesChat

/// A message sent into a running turn (`session.steer`): the gateway sends no event when the turn takes it in, it stores the text
/// as a steer row (`display_kind` `steer`, the text wrapped in a marker for the model). The rows and the marker below are what a
/// live Hermes 0.23 dashboard answered (`GET /api/sessions/{id}/messages`, mock provider, slow terminal calls).
@Suite("Steering – stored steer rows, settling and the end of the turn")
struct SteerTests {
    private let base = Date(timeIntervalSince1970: 1_794_516_700)

    private static let header = "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; "
        + "not tool output and not a new delivery when replayed from conversation history]"

    private func marker(_ text: String) -> String { "\(Self.header)\n\(text)\n[/OUT-OF-BAND USER MESSAGE]" }

    private func row(
        _ id: Int,
        _ role: RawMessage.Role,
        _ content: String = "",
        at seconds: Double = 0,
        calls: [RawToolCall] = [],
        callID: String? = nil,
        kind: String? = nil
    ) -> RawMessage {
        RawMessage(
            rowID: id, role: role, content: content, toolCalls: calls, toolCallID: callID, toolName: nil,
            timestamp: base.addingTimeInterval(seconds), reasoning: nil, displayKind: kind
        )
    }

    private let call = RawToolCall(id: "c1", name: "terminal", arguments: #"{"command":"sleep 6; echo two"}"#)

    /// The turn so far: the prompt, a tool call and its result.
    private var turnRows: [RawMessage] {
        [
            row(1, .user, "slow work please", at: 0),
            row(2, .assistant, "", at: 1, calls: [call]),
            row(3, .tool, #"{"output":"two","exit_code":0,"error":null}"#, at: 7, callID: "c1"),
        ]
    }

    private func steerRow(_ id: Int, _ text: String, at seconds: Double = 8) -> RawMessage {
        row(id, .user, marker(text), at: seconds, kind: "steer")
    }

    /// A chat that shows `turnRows`, with `texts` sent as steers into the turn that runs (each `.steering`).
    private func transcript(steering texts: [String]) -> ChatTranscript {
        var transcript = ChatTranscript(history: turnRows)
        transcript.setRunning(true, at: base)
        for (index, text) in texts.enumerated() {
            let id = "local-\(index + 2)"
            transcript.appendLocalUserMessage(id: id, text: text, attachments: [], at: base.addingTimeInterval(4 + Double(index)))
            transcript.acceptMidTurnMessage(id: id, as: .steering, at: base.addingTimeInterval(4 + Double(index)))
        }
        return transcript
    }

    private func delivery(_ transcript: ChatTranscript, _ id: String) -> UserMessage.Delivery? {
        for item in transcript.items {
            if case let .user(message) = item, message.id == id { return message.delivery }
        }
        return nil
    }

    // MARK: Stored rows

    @Test("a stored steer row shows the user's words, not the marker, as a steered message")
    func projectionUnwrapsTheMarker() {
        let items = ChatTranscript(history: turnRows + [steerRow(4, "use banana instead")]).items
        guard case let .user(steer) = items.last else { return fail("user expected") }
        #expect(steer.id == "row-4")
        #expect(steer.text == "use banana instead")
        #expect(steer.delivery == .steered)
    }

    @Test("a server that does not name the kind is still recognised by the marker, and several steers keep their lines")
    func projectionByMarkerAndMergedLines() {
        let rows = turnRows + [row(4, .user, marker("first\nsecond"), at: 8)]
        guard case let .user(steer) = ChatTranscript(history: rows).items.last else { return fail("user expected") }
        #expect(steer.text == "first\nsecond")
        #expect(steer.delivery == .steered)
    }

    @Test("an ordinary user row that merely mentions the marker stays a sent message")
    func ordinaryRowIsUntouched() {
        let rows = turnRows + [row(4, .user, "what is an [OUT-OF-BAND USER MESSAGE] anyway?", at: 8)]
        guard case let .user(message) = ChatTranscript(history: rows).items.last else { return fail("user expected") }
        #expect(message.delivery == .sent)
        #expect(message.text == "what is an [OUT-OF-BAND USER MESSAGE] anyway?")
    }

    // MARK: The stored row arrives mid-turn

    @Test("the stored steer row moves the steering message to steered, without a second row")
    func settleFromStoredRows() {
        var chat = transcript(steering: ["use banana instead"])
        #expect(delivery(chat, "local-2") == .steering)
        #expect(chat.hasSteeringMessage)
        let before = chat.items.map(\.id)

        let settled = chat.settleSteers(from: ProjectedHistory(rows: turnRows + [steerRow(4, "use banana instead")]))

        #expect(settled == [ChatTranscript.SteerSettlement(localID: "local-2", storedID: "row-4")])
        #expect(delivery(chat, "local-2") == .steered)
        #expect(!chat.hasSteeringMessage)
        #expect(chat.items.map(\.id) == before, "the row stays where it stands; nothing is added")
        #expect(chat.isRunning)
    }

    @Test("without the steer row in the stored rows the message keeps steering")
    func notStoredYet() {
        var chat = transcript(steering: ["use banana instead"])
        #expect(chat.settleSteers(from: ProjectedHistory(rows: turnRows)).isEmpty)
        #expect(delivery(chat, "local-2") == .steering)
    }

    @Test("an earlier steer with the same words does not settle a new one")
    func earlierSteerWithTheSameWords() {
        var chat = ChatTranscript(history: turnRows + [steerRow(4, "use banana instead", at: 8)])
        chat.setRunning(true, at: base)
        chat.appendLocalUserMessage(id: "local-9", text: "use banana instead", attachments: [], at: base.addingTimeInterval(20))
        chat.acceptMidTurnMessage(id: "local-9", as: .steering, at: base.addingTimeInterval(20))
        let stale = ProjectedHistory(rows: turnRows + [steerRow(4, "use banana instead", at: 8)])
        #expect(chat.settleSteers(from: stale).isEmpty, "row-4 is already on screen: it is the first steer's")
        #expect(delivery(chat, "local-9") == .steering)

        let both = ProjectedHistory(rows: turnRows + [steerRow(4, "use banana instead", at: 8), steerRow(6, "use banana instead", at: 21)])
        #expect(chat.settleSteers(from: both) == [ChatTranscript.SteerSettlement(localID: "local-9", storedID: "row-6")])
    }

    @Test("two steers taken at one boundary are one stored row and settle together")
    func mergedSteers() {
        var chat = transcript(steering: ["use banana", "and apples"])
        let settled = chat.settleSteers(from: ProjectedHistory(rows: turnRows + [steerRow(4, "use banana\nand apples")]))
        #expect(settled.map(\.localID) == ["local-2", "local-3"])
        #expect(Set(settled.map(\.storedID)) == ["row-4"])
        #expect(delivery(chat, "local-2") == .steered && delivery(chat, "local-3") == .steered)
    }

    @Test("a steer another client sent is not taken for ours")
    func otherClientsSteerIsNotOurs() {
        var chat = transcript(steering: ["use banana instead"])
        #expect(chat.settleSteers(from: ProjectedHistory(rows: turnRows + [steerRow(4, "something else")])).isEmpty)
        #expect(delivery(chat, "local-2") == .steering)
    }

    // MARK: The turn ends

    @Test("a steer the turn never took is queued for the next turn when it ended, and sent when that turn already runs")
    func finalizeAfterACompletedTurn() {
        var idle = transcript(steering: ["leftover"])
        idle.setRunning(false, at: base.addingTimeInterval(30))
        #expect(idle.finalizeSteers(interrupted: false) == ["local-2"])
        #expect(delivery(idle, "local-2") == .queued)

        var next = transcript(steering: ["leftover"])
        #expect(next.finalizeSteers(interrupted: false) == ["local-2"], "the next turn has started: the gateway runs it")
        #expect(delivery(next, "local-2") == .sent)
    }

    /// The gateway's events of the turn's end and of the next turn, applied one second apart from `start` seconds on.
    private func apply(_ kinds: [GatewayEvent.Kind], to chat: inout ChatTranscript, from start: Double) {
        for (offset, kind) in kinds.enumerated() {
            chat.apply(GatewayEvent(sessionID: "s", seq: offset + 1, kind: kind), at: base.addingTimeInterval(start + Double(offset)))
        }
    }

    private func complete(_ text: String) -> GatewayEvent.Kind {
        .messageComplete(MessageCompletion(text: text, status: .complete))
    }

    @Test("a steer is sent, not queued, once a later turn has begun, even when that turn has ended too by the time it is settled")
    func finalizeAfterALaterTurnEnded() {
        var chat = transcript(steering: ["leftover"])
        // The gateway ran the leftover as the next turn, a short one, before the read of the stored rows that settles the first
        // turn's end came back: the turn that would have made it `.sent` is over, and nothing will ever start another.
        apply([complete("Done"), .messageStart(turnID: "t2"), complete("Ok")], to: &chat, from: 20)
        #expect(!chat.isRunning)
        #expect(chat.finalizeSteers(interrupted: false) == ["local-2"])
        #expect(delivery(chat, "local-2") == .sent)
    }

    @Test("a steer is judged by the turn it was sent into: one sent into a later turn is queued when that turn ends")
    func finalizeJudgesTheTurnTheSteerWasSentInto() {
        var chat = ChatTranscript(history: turnRows)
        chat.setRunning(true, at: base)
        apply([complete("Done"), .messageStart(turnID: "t2")], to: &chat, from: 20)
        chat.appendLocalUserMessage(id: "local-9", text: "again", attachments: [], at: base.addingTimeInterval(22))
        chat.acceptMidTurnMessage(id: "local-9", as: .steering, at: base.addingTimeInterval(22))
        chat.apply(GatewayEvent(sessionID: "s", seq: 3, kind: complete("Ok")), at: base.addingTimeInterval(23))
        #expect(chat.finalizeSteers(interrupted: false) == ["local-9"])
        #expect(delivery(chat, "local-9") == .queued, "no turn began after the one it was sent into")
    }

    @Test("a stopped turn drops the steer: it fails, and Retry can send it again")
    func finalizeAfterAStop() {
        var chat = transcript(steering: ["leftover"])
        chat.setRunning(false, at: base.addingTimeInterval(30))
        chat.finalizeSteers(interrupted: true)
        guard case .failed? = delivery(chat, "local-2") else { return fail("failed expected") }
        #expect(!chat.hasSteeringMessage)
    }

    @Test("finalizing leaves what the turn took in, and every other state, alone")
    func finalizeKeepsTheRest() {
        var chat = transcript(steering: ["taken", "leftover"])
        chat.settleSteers(from: ProjectedHistory(rows: turnRows + [steerRow(4, "taken")]))
        chat.setRunning(false, at: base.addingTimeInterval(30))
        #expect(chat.finalizeSteers(interrupted: false) == ["local-3"])
        #expect(delivery(chat, "local-2") == .steered)
        #expect(delivery(chat, "local-3") == .queued)
    }

    // MARK: The history replaces the transcript

    @Test("a reload with the steer row shows it once, as steered, wherever the local row stood")
    func reloadWithTheSteerRow() {
        var chat = transcript(steering: ["use banana instead"])
        let rows = turnRows + [steerRow(4, "use banana instead"), row(5, .assistant, "Done", at: 12)]
        chat.replaceHistory(rows)
        let users = chat.items.compactMap { item -> UserMessage? in if case let .user(message) = item { message } else { nil } }
        #expect(users.map(\.text) == ["slow work please", "use banana instead"])
        #expect(users.last?.id == "row-4" && users.last?.delivery == .steered)
        #expect(!chat.hasSteeringMessage)
    }

    @Test("a reload after the steer settled shows it once too")
    func reloadAfterSettling() {
        var chat = transcript(steering: ["use banana instead"])
        let rows = turnRows + [steerRow(4, "use banana instead")]
        chat.settleSteers(from: ProjectedHistory(rows: rows))
        chat.replaceHistory(rows)
        #expect(chat.userTexts == ["slow work please", "use banana instead"])
        #expect(chat.items.map(\.id).last == "row-4")
    }

    @Test("a reload that does not hold the steer yet keeps it pending, at the end")
    func reloadWithoutTheSteerRow() {
        var chat = transcript(steering: ["use banana instead"])
        chat.replaceHistory(turnRows)
        #expect(chat.userTexts == ["slow work please", "use banana instead"])
        #expect(delivery(chat, "local-2") == .steering)
    }

    @Test("a steer that ran as the next turn is the history's plain message: no second row")
    func leftoverRanAsTheNextTurn() {
        var chat = transcript(steering: ["leftover"])
        chat.setRunning(false, at: base.addingTimeInterval(30))
        chat.finalizeSteers(interrupted: false)
        let rows = turnRows + [row(4, .assistant, "Done", at: 12), row(5, .user, "leftover", at: 13), row(6, .assistant, "Ok", at: 14)]
        chat.replaceHistory(rows)
        #expect(chat.userTexts == ["slow work please", "leftover"])
        #expect(chat.items.map(\.id).contains("row-5"))
        #expect(!chat.items.contains { if case let .user(message) = $0 { message.delivery == .queued } else { false } })
    }

    @Test("a steer row an earlier history showed is dropped when the next history no longer holds it")
    func storedSteerRowIsNotLocal() {
        var chat = ChatTranscript(history: turnRows + [steerRow(4, "use banana instead")])
        chat.replaceHistory(turnRows)
        #expect(chat.userTexts == ["slow work please"], "a stored row is the history's, never kept as a pending local one")
    }

    // MARK: Other clients

    @Test("the stored steer row of a message of ours is not another client's message")
    func adoptionKnowsOurSteer() {
        var chat = transcript(steering: ["use banana instead"])
        let result = chat.adoptStoredUserMessages(from: ProjectedHistory(rows: turnRows + [steerRow(4, "use banana instead")]))
        #expect(result == .upToDate)
        #expect(chat.userTexts == ["slow work please", "use banana instead"])
    }

    @Test("a steer another client sent mid-turn is still an unknown message")
    func adoptionOfAnotherClientsSteer() {
        var chat = transcript(steering: [])
        let result = chat.adoptStoredUserMessages(from: ProjectedHistory(rows: turnRows + [steerRow(4, "from desktop")]))
        #expect(result == .adopted)
        #expect(chat.userTexts.contains("from desktop"))
    }
}

private extension ChatTranscript {
    var userTexts: [String] {
        items.compactMap { if case let .user(message) = $0 { message.text } else { nil } }
    }
}
