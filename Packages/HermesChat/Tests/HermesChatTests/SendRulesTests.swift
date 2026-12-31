import Foundation
import HermesCore
import Testing

@testable import HermesChat

@Suite("Send rules")
struct SendRulesTests {
    private func tap(isEditing: Bool = false, command: String? = nil, question: String? = nil, isTurnRunning: Bool = false) -> String {
        let tap: SendRules.Tap<String, String> = SendRules.tap(
            isEditing: isEditing, command: command, question: question, isTurnRunning: isTurnRunning
        )
        return switch tap {
        case .commitEdit: "edit"
        case let .runCommand(command): "command \(command)"
        case let .answer(question): "answer \(question)"
        case .sendWhileBusy: "busy"
        case .newMessage: "new"
        }
    }

    @Test("a tap on Send: an edit first, then a command, then the open question, then the running turn")
    func tapPriority() {
        #expect(tap(isEditing: true, command: "c", question: "q", isTurnRunning: true) == "edit")
        #expect(tap(command: "c", question: "q", isTurnRunning: true) == "command c")
        #expect(tap(question: "q", isTurnRunning: true) == "answer q")
        #expect(tap(isTurnRunning: true) == "busy")
        #expect(tap() == "new")
    }

    @Test("what a mid-turn send does: the preference, but attachments, a blocked turn and Add to Queue always queue")
    func busyDelivery() {
        func delivery(
            queues: Bool = false, forced: Bool = false, attachments: Bool = false, blocked: Bool = false
        ) -> BusyDelivery {
            SendRules.busyDelivery(prefersQueue: queues, forceQueue: forced, hasAttachments: attachments, isBlocked: blocked)
        }
        #expect(delivery() == .steer)
        #expect(delivery(queues: true) == .queue)
        #expect(delivery(forced: true) == .queue)
        #expect(delivery(attachments: true) == .queue)
        #expect(delivery(blocked: true) == .queue)
    }

    @Test("Send now steers into a running turn, submits when idle, and leaves attachments queued until the turn ends")
    func sendNow() {
        #expect(SendRules.sendNow(isTurnRunning: true, hasAttachments: false) == .steer)
        #expect(SendRules.sendNow(isTurnRunning: true, hasAttachments: true) == nil)
        #expect(SendRules.sendNow(isTurnRunning: false, hasAttachments: false) == .submit)
        #expect(SendRules.sendNow(isTurnRunning: false, hasAttachments: true) == .submit)
    }

    private func drains(
        running: Bool = false,
        paused: Bool = false,
        empty: Bool = false,
        inFlight: Int = 0,
        awaiting: Bool = false,
        reconnecting: Bool = false,
        unsettled: Bool = false
    ) -> Bool {
        SendRules.drainsQueue(
            isTurnRunning: running, isPaused: paused, isQueueEmpty: empty, deliveriesInFlight: inFlight,
            isAwaitingRequest: awaiting, isReconnecting: reconnecting, hasUnsettledMessage: unsettled
        )
    }

    @Test("the queue drains only when nothing stands in the way, and each thing that can does")
    func drain() {
        #expect(drains())
        #expect(!drains(running: true))
        #expect(!drains(paused: true))
        #expect(!drains(empty: true))
        #expect(!drains(inFlight: 1))
        #expect(!drains(awaiting: true))
        #expect(!drains(reconnecting: true))
        #expect(!drains(unsettled: true))
    }

    @Test("a message still on its way, held by the server or steering keeps the queue waiting; a settled one does not")
    func unsettledMessages() {
        let unsettled: [UserMessage.Delivery] = [.sending, .waiting, .queued, .steering]
        let settled: [UserMessage.Delivery] = [.sent, .steered, .failed("no")]
        for (delivery, expected) in unsettled.map({ ($0, true) }) + settled.map({ ($0, false) }) {
            var transcript = ChatTranscript()
            transcript.appendLocalUserMessage(id: "local-1", text: "a", attachments: [], at: .now, delivery: delivery)
            #expect(transcript.hasUnsettledOutgoingMessage == expected, "\(delivery)")
        }
    }

    @Test("a message is unsent, so not in the server's history, while it is sending, waiting or failed")
    func unsent() {
        func isUnsent(_ delivery: UserMessage.Delivery) -> Bool {
            UserMessage(id: "local-1", text: "a", delivery: delivery).isUnsent
        }
        #expect(isUnsent(.sending) && isUnsent(.waiting) && isUnsent(.failed("no")))
        #expect(!isUnsent(.sent) && !isUnsent(.queued) && !isUnsent(.steering) && !isUnsent(.steered))
    }

    @Test("messages wait for a socket that is known to be down, not for one that is connecting")
    func connection() {
        let states: [(GatewayConnectionState, holds: Bool, reconnecting: Bool)] = [
            (.connected, false, false), (.connecting, false, false), (.disconnected, true, true),
            (.reconnecting(attempt: 1, retryIn: 1), true, true), (.failed(reason: "refused"), true, false),
        ]
        for (state, holds, reconnecting) in states {
            #expect(state.holdsSendsBack == holds, "\(state)")
            #expect(state.isReconnecting == reconnecting, "\(state)")
        }
    }

    @Test("the server's receipt decides how the row shows", arguments: [
        (SubmitReceipt.Status.streaming, UserMessage.Delivery.sent), (.queued, .queued), (.steered, .steering),
    ])
    func receipt(status: SubmitReceipt.Status, delivery: UserMessage.Delivery) {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "a", attachments: [], at: .now)
        transcript.recordReceipt(status, of: "local-1", at: .now)
        guard case let .user(message)? = transcript.items.last else { return #expect(Bool(false), "no row") }
        #expect(message.delivery == delivery)
    }

    @Test("an answer starts a turn only for a message not held for later, when no event has told of it")
    func startsTurn() {
        #expect(SendRules.startsTurn(.streaming, sawEventsSinceSubmit: false, isTurnRunning: false))
        #expect(!SendRules.startsTurn(.queued, sawEventsSinceSubmit: false, isTurnRunning: false))
        #expect(!SendRules.startsTurn(.steered, sawEventsSinceSubmit: false, isTurnRunning: false))
        #expect(!SendRules.startsTurn(.streaming, sawEventsSinceSubmit: true, isTurnRunning: false))
        #expect(!SendRules.startsTurn(.streaming, sawEventsSinceSubmit: false, isTurnRunning: true))
    }

    @Test("only a submit that went out and got no answer may be on the server")
    func mayBeOnServer() {
        let unanswered: [GatewayError] = [.closed(code: nil), .timeout(method: "prompt.submit"), .decoding("bad")]
        for error in unanswered {
            #expect(SendRules.mayBeOnServer(submitted: true, error: error), "\(error)")
            #expect(!SendRules.mayBeOnServer(submitted: false, error: error), "\(error) before the submit")
        }
        #expect(!SendRules.mayBeOnServer(submitted: true, error: GatewayError.rpc(code: 4009, message: "busy")))
        #expect(!SendRules.mayBeOnServer(submitted: true, error: GatewayError.notConnected))
        #expect(!SendRules.mayBeOnServer(submitted: true, error: CancellationError()))
    }

    @Test("an upload the network dropped is tried three times, any other failure once")
    func uploadRetries() {
        let dropped = DashboardError.unreachable("offline")
        #expect(SendRules.uploadRetryDelay(after: dropped, retries: 0) == .seconds(2))
        #expect(SendRules.uploadRetryDelay(after: dropped, retries: 1) == .seconds(4))
        #expect(SendRules.uploadRetryDelay(after: dropped, retries: 2) == nil)
        #expect(SendRules.uploadRetryDelay(after: CancellationError(), retries: 0) == nil)
    }

    private let sentAt = Date(timeIntervalSince1970: 1000)

    private func row(_ id: Int?, _ content: String, role: RawMessage.Role = .user, at offset: TimeInterval = 0) -> RawMessage {
        RawMessage(rowID: id, role: role, content: content, timestamp: sentAt.addingTimeInterval(offset))
    }

    private func storedCopy(_ rows: [RawMessage], shown: Set<String> = [], taken: Set<Int> = []) -> Int? {
        SendRules.storedCopyRowID(in: rows, texts: [" hello "], sentAt: sentAt, shownItemIDs: shown, takenRowIDs: taken)
    }

    @Test("the stored copy is the newest user row with the same text")
    func storedCopyMatches() {
        #expect(storedCopy([row(1, "hello"), row(2, "hello\n"), row(3, "other"), row(4, "hello", role: .assistant)]) == 2)
        #expect(storedCopy([row(1, "other")]) == nil)
        #expect(storedCopy([row(nil, "hello")]) == nil)
    }

    @Test("a row the transcript shows or another message owns is not the copy")
    func storedCopySkipsKnownRows() {
        #expect(storedCopy([row(1, "hello"), row(2, "hello")], shown: ["row-2"]) == 1)
        #expect(storedCopy([row(1, "hello"), row(2, "hello")], taken: [2]) == 1)
    }

    @Test("a row older than the message by more than the clocks may differ is another message")
    func storedCopySkew() {
        #expect(storedCopy([row(1, "hello", at: -SendRules.storedCopySkew)]) == 1)
        #expect(storedCopy([row(1, "hello", at: -SendRules.storedCopySkew - 1)]) == nil)
    }

    @Test("messages that come back to the composer stand in order above what was typed")
    func returningDraft() {
        #expect(SendRules.draft(returning: ["one", "", "two"], to: " typed \n") == "one\n\ntwo\n\ntyped")
        #expect(SendRules.draft(returning: ["one"], to: "  ") == "one")
        #expect(SendRules.draft(returning: [""], to: " typed ") == "typed")
    }
}
