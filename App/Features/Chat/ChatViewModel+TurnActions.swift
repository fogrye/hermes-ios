import Foundation
import HermesChat
import HermesCore

/// The turn footer's Branch: a new chat that shares the history up to and including this turn (`session.branch` with
/// `count`, the first N visible user/assistant rows of the source history, as the server's `_visible_branch_history`).
extension ChatViewModel {
    /// How many rows a branch through `rowID` keeps: the user and assistant rows with text up to and including it.
    nonisolated static func branchCount(rows: [RawMessage], throughRowID rowID: Int) -> Int {
        rows.filter { row in
            (row.rowID ?? .max) <= rowID && (row.role == .user || row.role == .assistant)
                && !row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    /// The text Copy and Share take for the turn that ends with the bubble `itemID` (see `TurnActions.text`).
    func turnText(endingAt itemID: String) -> String {
        TurnActions.text(endingAt: itemID, in: transcript.items)
    }

    func branchTurn(_ turn: TurnActions) {
        Task {
            guard let rowID = turn.rowID else {
                // A turn that is not persisted yet can only be the newest: branch the whole chat.
                if turn.isLast { await branchChat() } else { errorMessage = "This turn is not saved on the server yet." }
                return
            }
            guard let stored = storedSessionID,
                  let rows = try? await dashboard.messages(sessionID: stored, profile: target.profile) else {
                errorMessage = "Branch failed: could not read the conversation."
                return
            }
            let count = Self.branchCount(rows: rows, throughRowID: rowID)
            guard count > 0 else { return }
            await branchChat(messageCount: turn.isLast ? nil : count)
        }
    }
}
