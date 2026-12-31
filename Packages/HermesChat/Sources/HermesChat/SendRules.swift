import Foundation
import HermesCore

/// What happens to a message the user sends, as decisions on plain values (the turn, the connection, the queue, the server's
/// answer). The chat's view model gathers the facts, asks here and carries the answer out; nothing here does any work.
public enum SendRules {
    // MARK: A tap on Send

    /// What a tap on Send does.
    public enum Tap<Command, Question> {
        /// The composer holds an edit of an earlier message: the chat is rewound to it.
        case commitEdit
        case runCommand(Command)
        /// The draft is the answer to the one open question.
        case answer(Question)
        case sendWhileBusy
        case newMessage
    }

    /// `command` and `question` are given only when the composer holds sendable text without attachments.
    public static func tap<Command, Question>(
        isEditing: Bool, command: Command?, question: Question?, isTurnRunning: Bool
    ) -> Tap<Command, Question> {
        if isEditing { return .commitEdit }
        if let command { return .runCommand(command) }
        if let question { return .answer(question) }
        return isTurnRunning ? .sendWhileBusy : .newMessage
    }

    // MARK: While a turn runs

    /// What a send mid-turn does. The Send button follows the preference; "Add to Queue" (`forceQueue`) always queues.
    /// Attachments cannot ride a steer and a turn parked on an approval would leave it undelivered: both queue.
    public static func busyDelivery(
        prefersQueue: Bool, forceQueue: Bool, hasAttachments: Bool, isBlocked: Bool
    ) -> BusyDelivery {
        forceQueue || prefersQueue || hasAttachments || isBlocked ? .queue : .steer
    }

    /// The queue strip's "Send now": into the running turn, plainly when there is none. `nil`: it stays queued (attachments
    /// cannot ride a steer, so they wait for the turn to end).
    public static func sendNow(isTurnRunning: Bool, hasAttachments: Bool) -> SendNow? {
        guard isTurnRunning else { return .submit }
        return hasAttachments ? nil : .steer
    }

    /// Whether the next queued message goes out now (Desktop's queue drain). Never while a delivery is in flight, an approval
    /// waits, the queue is paused or the socket is down, and never while an earlier message is still unsettled: one the server
    /// holds for its next turn would swallow a second one sent now (merged, and run twice). This is asked after every batch of
    /// a streaming reply, so the transcript is only searched (`hasUnsettledMessage`) when all the cheap conditions allow it.
    public static func drainsQueue(
        isTurnRunning: Bool,
        isPaused: Bool,
        isQueueEmpty: Bool,
        deliveriesInFlight: Int,
        isAwaitingRequest: Bool,
        isReconnecting: Bool,
        hasUnsettledMessage: @autoclosure () -> Bool
    ) -> Bool {
        !isTurnRunning && !isPaused && !isQueueEmpty && deliveriesInFlight == 0 && !isAwaitingRequest && !isReconnecting
            && !hasUnsettledMessage()
    }

    // MARK: The server's answer

    /// Whether the answer to a submit means a turn starts that this device has not heard of yet: the message was not held for
    /// later (queued, steered) and no event of the session arrived since it was submitted.
    public static func startsTurn(
        _ status: SubmitReceipt.Status, sawEventsSinceSubmit: Bool, isTurnRunning: Bool
    ) -> Bool {
        status == .streaming && !sawEventsSinceSubmit && !isTurnRunning
    }

    /// An error after which the server may well have the message: the submit was written and no answer came back.
    public static func mayBeOnServer(submitted: Bool, error: any Error) -> Bool {
        guard submitted else { return false }
        return switch error as? GatewayError {
        case .closed?, .timeout?, .decoding?: true
        default: false
        }
    }

    /// How long to wait before an upload that failed is tried again, `nil` when it has failed for good: an upload is tried
    /// three times when the network drops it.
    public static func uploadRetryDelay(after error: any Error, retries: Int) -> Duration? {
        guard case .unreachable? = error as? DashboardError, retries < 2 else { return nil }
        return .seconds((retries + 1) * 2)
    }

    // MARK: Never twice

    /// How much older than the message a stored row may be and still be it (the server's clock is not this device's).
    public static let storedCopySkew: TimeInterval = 300

    /// The stored row of a message whose submit ended without an answer: the newest user row that says one of `texts`, is not
    /// older than the message and is not one the transcript already shows or knows as another message's.
    public static func storedCopyRowID(
        in rows: [RawMessage],
        texts: [String],
        sentAt: Date,
        shownItemIDs: Set<String>,
        takenRowIDs: Set<Int>
    ) -> Int? {
        let wanted = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let earliest = sentAt.addingTimeInterval(-storedCopySkew)
        return rows.last { row in
            guard row.role == .user, let id = row.rowID, !shownItemIDs.contains("row-\(id)"), !takenRowIDs.contains(id),
                  (row.timestamp ?? .distantFuture) >= earliest else { return false }
            let text = UserContentParser.parse(row.content).text.trimmingCharacters(in: .whitespacesAndNewlines)
            return wanted.contains(text) || wanted.contains(row.content.trimmingCharacters(in: .whitespacesAndNewlines))
        }?.rowID
    }

    // MARK: Nothing is lost

    /// The composer's text after messages that did not go out come back to it: theirs, oldest first, then what was typed.
    public static func draft(returning texts: [String], to typed: String) -> String {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return (texts.filter { !$0.isEmpty } + (typed.isEmpty ? [] : [typed])).joined(separator: "\n\n")
    }
}

/// What a send does while a turn runs.
public enum BusyDelivery: Equatable, Sendable {
    /// Inject it into the turn after its next tool call (`session.steer`).
    case steer
    /// Keep it on this device and send it when the turn ends.
    case queue
}

/// How a queued message goes out on "Send now".
public enum SendNow: Equatable, Sendable {
    case steer, submit
}

extension GatewayConnectionState {
    /// The socket was up or coming up and is gone.
    public var isReconnecting: Bool {
        switch self {
        case .reconnecting, .disconnected: true
        case .connecting, .connected, .failed: false
        }
    }

    /// The socket is known to be down (refused included): a message sent now cannot go out and waits for it. A socket that is
    /// just connecting is not known to be down (a send then waits for it, as it always did).
    public var holdsSendsBack: Bool {
        switch self {
        case .reconnecting, .disconnected, .failed: true
        case .connecting, .connected: false
        }
    }
}

extension UserMessage {
    /// Not (yet) in the server's history: still sending, or it failed.
    public var isUnsent: Bool {
        switch delivery {
        case .sending, .waiting, .failed: true
        case .sent, .queued, .steering, .steered: false
        }
    }
}

extension ChatTranscript {
    /// A message of ours is still on its way (its row is shown before its delivery is counted), the server took it while it
    /// was still finishing a turn and holds it for the next one, or a steer waits for the turn to take it (a turn that ends
    /// first runs it as its next turn).
    public var hasUnsettledOutgoingMessage: Bool {
        items.contains {
            guard case let .user(message) = $0 else { return false }
            return message.delivery == .sending || message.delivery == .waiting || message.delivery == .queued
                || message.delivery == .steering
        }
    }

    /// The row shows how the server took the message: queued, waiting for the running turn to take it in (steering), or
    /// plainly sent.
    public mutating func recordReceipt(_ status: SubmitReceipt.Status, of id: String, at date: Date) {
        switch status {
        case .streaming: updateDelivery(of: id, to: .sent)
        case .queued: updateDelivery(of: id, to: .queued)
        case .steered: acceptMidTurnMessage(id: id, as: .steering, at: date)
        }
    }
}
