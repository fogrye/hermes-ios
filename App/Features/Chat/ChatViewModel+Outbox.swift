import Foundation
import HermesChat
import HermesCore

/// The outbox: what is sent while the gateway socket is down.
///
/// The gateway's requests wait at most 15 s for a socket and then fail. A message sent into a dead connection therefore
/// showed as sending (the status line, "Working" in the header) for those 15 s, then failed with the connection still gone;
/// and one that went out as the socket came back raced the history the reconnect reads (the turn it started could end
/// before that read and leave the chat "running" for good). Now a message sent while the socket is *known* to be down
/// (reconnecting, disconnected, or refused) is shown as "Waiting to send", is not a turn and is never "working", and is held
/// here. When the socket is back and the history has been read again it goes out, once and in order. A message whose submit
/// ended without an answer may be on the server all the same: before it is sent again the stored tail is asked, so a retry
/// never sends it twice (the gateway's `prompt.submit` carries no client message id to make it idempotent by itself).
extension ChatViewModel {
    /// The socket is known to be down: a message sent now cannot go out and waits in the outbox. A socket that is just
    /// connecting is not known to be down (a send then waits for it, as it always did).
    var holdsSendsBack: Bool {
        switch connection {
        case .reconnecting, .disconnected, .failed: true
        case .connecting, .connected: false
        }
    }

    /// Whether `message` waits for the connection instead of going out now. A rewind (edit, regenerate) is a decision about
    /// the history as it is, not something to carry out later.
    func holdsBack(_ message: OutgoingMessage) -> Bool {
        guard holdsSendsBack else { return false }
        if case .rewind = message.route { return false }
        return true
    }

    /// Puts `message` (already shown, `.waiting`) in line for the connection.
    func park(_ message: OutgoingMessage) {
        if !outbox.contains(message.localID) { outbox.append(message.localID) }
    }

    /// The connection is up and the history has been read: everything that waited goes out, oldest first, each once.
    func flushOutbox() {
        guard !holdsSendsBack, !outbox.isEmpty else { return }
        let waiting = outbox
        outbox = []
        var sent = false
        for id in waiting {
            // A message the user took back, or one the history replaced, is not in the transcript as waiting any more.
            guard let message = outgoing[id], case .waiting? = userMessage(id: id)?.delivery else { continue }
            let date = now()
            updateTranscript { $0.updateDelivery(of: id, to: .sending, restampedAt: date) }
            enqueueDelivery(message)
            sent = true
        }
        // One refresh for the lot, after every delivery is counted (a drain triggered between two would send behind them).
        if sent { transcriptDidChange() }
    }

    /// The screen closes with messages still waiting: they go back into the draft (never sent behind the user's back, never
    /// lost), as the local queue's do.
    func restoreOutboxToDraft() {
        let held = outbox.compactMap { id -> OutgoingMessage? in
            guard case .waiting? = userMessage(id: id)?.delivery else { return nil }
            return outgoing[id]
        }
        outbox = []
        guard !held.isEmpty else { return }
        let texts = held.map(\.text).filter { !$0.isEmpty }
        let typed = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        composer.draft = (texts + (typed.isEmpty ? [] : [typed])).joined(separator: "\n\n")
    }

    // MARK: Sending twice

    /// An error after which the server may well have the message: the frame was written and no answer came back.
    nonisolated static func mayHaveReachedServer(_ error: any Error) -> Bool {
        switch error as? GatewayError {
        case .closed?, .timeout?, .decoding?: true
        default: false
        }
    }

    /// How much older than the message a stored row may be and still be it (the server's clock is not this device's).
    nonisolated static let storedCopySkew: TimeInterval = 300

    /// Whether the server turned out to have `message` already (an earlier attempt ended without an answer): it is then sent,
    /// under the row it has there, and nothing goes out.
    func adoptedStoredCopy(of message: OutgoingMessage) async -> Bool {
        guard message.maybeSent, let rowID = await storedCopy(of: message) else { return false }
        outgoing[message.localID] = nil
        controls.books.userRowIDs[message.localID] = rowID
        updateTranscript { $0.updateDelivery(of: message.localID, to: .sent) }
        keepRowIdentity("row-\(rowID)", of: message.localID)
        transcriptDidChange()
        return true
    }

    /// The stored row of `message`: the newest user row after it that says the same and is not one of the rows the transcript
    /// already shows. Only a plain text message can be told this way (a message with pictures or files stores references, not
    /// its text); for those `nil` means "send it".
    private func storedCopy(of message: OutgoingMessage) async -> Int? {
        guard message.attachments.isEmpty, let stored = storedSessionID, let sentAt = userMessage(id: message.localID)?.timestamp,
              let rows = try? await dashboard.recentMessages(sessionID: stored, profile: target.profile, limit: Self.storedTailLimit)
        else { return nil }
        let shown = Set(transcript.items.map(\.id))
        let taken = Set(controls.books.userRowIDs.values)
        let wanted = [message.text, promptText(for: message)].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let earliest = sentAt.addingTimeInterval(-Self.storedCopySkew)
        return rows.last { row in
            guard row.role == .user, let id = row.rowID, !shown.contains("row-\(id)"), !taken.contains(id),
                  (row.timestamp ?? .distantFuture) >= earliest else { return false }
            let text = UserContentParser.parse(row.content).text.trimmingCharacters(in: .whitespacesAndNewlines)
            return wanted.contains(text) || wanted.contains(row.content.trimmingCharacters(in: .whitespacesAndNewlines))
        }?.rowID
    }
}
