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
    var holdsSendsBack: Bool { connection.holdsSendsBack }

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
        composer.draft = SendRules.draft(returning: held.map(\.text), to: composer.draft)
    }

    // MARK: Sending twice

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
        return SendRules.storedCopyRowID(
            in: rows, texts: [message.text, promptText(for: message)], sentAt: sentAt,
            shownItemIDs: Set(transcript.items.map(\.id)), takenRowIDs: Set(controls.books.userRowIDs.values)
        )
    }
}
