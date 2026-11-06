import HermesChat
import HermesCore

/// The action row under a finished assistant turn (Desktop's turn footer): Branch, Copy, Regenerate and a "…" menu.
/// A turn is everything between two user messages; the row sits under the turn's last assistant bubble.
nonisolated struct TurnActions: Identifiable, Hashable {
    /// Stable across re-keying (the first id of the final bubble).
    var id: String
    /// The transcript item of the final bubble (its current id: regenerate and branch address the transcript, not the row).
    var itemID: String
    /// The text of every assistant bubble of the turn, in order, separated by a blank line.
    var text: String
    /// The server row of the final bubble (`row-N`), when it is persisted.
    var rowID: Int?
    /// The newest turn: its row is always shown; the rows of earlier turns show once the user taps the turn.
    var isLast: Bool

    /// The final bubble of every finished turn, keyed by its item id. `isRunning`: the newest turn is still going, so it
    /// has no row yet (and an earlier bubble of a running turn is never final). A bubble that streams or has no text has
    /// none either.
    static func collect(items: [TranscriptItem], isRunning: Bool, aliases: [String: String] = [:]) -> [String: TurnActions] {
        var found: [String: TurnActions] = [:]
        var texts: [String] = []
        var final: AssistantMessage?
        var newestKey: String?

        func close(isNewest: Bool) {
            defer { texts = []; final = nil }
            guard let message = final, !isNewest || !isRunning else { return }
            let key = message.id
            found[key] = TurnActions(
                id: "turn-\(aliases[key] ?? key)", itemID: key, text: texts.joined(separator: "\n\n"),
                rowID: ChatViewModel.rowID(fromItemID: key), isLast: false
            )
            if isNewest { newestKey = key }
        }

        for item in items {
            switch item {
            case .user:
                close(isNewest: false)
            case let .assistant(message):
                let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isStreaming, !text.isEmpty else { continue }
                texts.append(text)
                final = message
            case .reasoning, .tool, .notice:
                break
            }
        }
        close(isNewest: true)
        if let newestKey { found[newestKey]?.isLast = true }
        return found
    }
}
