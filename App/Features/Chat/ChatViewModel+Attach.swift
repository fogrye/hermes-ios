import Foundation
import HermesChat
import HermesCore

/// What follows an `attach()`: the retries of one that failed, and the messages sent while its history was being read.
extension ChatViewModel {
    /// The pauses before each retry of a failed attach; every retry is a whole attach (the resume's own wait is 30 s).
    nonisolated static let attachRetryDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30)]

    /// An attach that failed on a socket that stays up (the resume timed out, or the history read failed while a restarted server
    /// was still starting) is tried again, quietly, after growing pauses. Until one succeeds there is no runtime, so the session's
    /// events are dropped and the transcript stays what it showed when the socket dropped: a turn that ended meanwhile would
    /// show as running for good. A new drop of the socket ends the retries (the next connect attaches again).
    func retryAttach() {
        attachRetry?.cancel()
        attachRetry = Task { [weak self, sleep] in
            for delay in Self.attachRetryDelays {
                try? await sleep(delay)
                guard let self, !Task.isCancelled, connection == .connected, needsAttach else { return }
                needsAttach = false
                if await attach(announcingFailure: false) { return }
            }
        }
    }

    /// A message submitted while the history was in flight may be missing from it (the fetch can predate the server's
    /// write) and `replaceHistory` drops sent messages as "already in the history": put the missing ones back.
    /// A message is in the history when its server row id (`row-N`) is there; without a row id the text decides.
    /// Returns whether a turn those messages started is still running even if the resume said idle: one the history lacks
    /// (the fetch predates it), or one it holds while its reply is not stored yet. A turn the history holds with its reply
    /// (`historyIsSettled`) already ran and finished inside the read: its events were dropped as "already stored", so
    /// nothing would ever end a running state set for it (Stop and "Working" for good).
    func reinstateMessagesSentDuringAttach(historyIsSettled: Bool = false) -> Bool {
        let sent = attachBuffer.sent
        attachBuffer.sent = []
        let ids = Set(transcript.items.map(\.id))
        var historyTexts = transcript.items.compactMap { item -> String? in
            if case let .user(message) = item, !message.id.hasPrefix("local-") { return message.text }
            return nil
        }
        var running = false
        for (message, rowID) in sent.map({ ($0.message, $0.rowID) }) {
            if let rowID {
                if ids.contains("row-\(rowID)") {
                    running = running || !historyIsSettled
                    continue
                }
            } else if let index = historyTexts.firstIndex(of: message.text) {
                historyTexts.remove(at: index)
                running = running || !historyIsSettled
                continue
            }
            updateTranscript {
                $0.appendLocalUserMessage(
                    id: message.id, text: message.text, attachments: message.attachments, at: message.timestamp ?? now()
                )
                $0.updateDelivery(of: message.id, to: .sent)
            }
            running = true
        }
        return running
    }
}
