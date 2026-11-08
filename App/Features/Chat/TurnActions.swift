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
    /// The turn's number: how many user messages the chat holds up to and including the one that started it.
    var number = 0
    /// How many artifacts the turn made or was given (files, pictures, code, pages, attachments). Known in the row's first
    /// frame: it is derived with the row (only for the rows that show), not when the button is drawn.
    var artifactCount = 0

    /// The final bubble of every finished turn, keyed by its item id. `isRunning`: the newest turn is still going, so it
    /// has no row yet (and an earlier bubble of a running turn is never final). A bubble that streams or has no text has
    /// none either. `revealed` are the turn row ids the user opened; with the newest turn they are the rows that show, so
    /// only their artifacts are counted (`cwd`: the chat's folder).
    static func collect(
        items: [TranscriptItem], isRunning: Bool, aliases: [String: String] = [:], revealed: Set<String> = [], cwd: String? = nil
    ) -> [String: Self] {
        var found: [String: Self] = [:]
        var texts: [String] = []
        var final: AssistantMessage?
        var newestKey: String?
        var number = 0
        var turnStart = 0

        func close(isNewest: Bool, at end: Int) {
            defer { texts = []; final = nil }
            guard let message = final, !isNewest || !isRunning else { return }
            let key = message.id
            var turn = Self(
                id: "turn-\(aliases[key] ?? key)", itemID: key, text: texts.joined(separator: "\n\n"),
                rowID: ChatViewModel.rowID(fromItemID: key), isLast: false
            )
            turn.number = number
            if isNewest || revealed.contains(turn.id) {
                turn.artifactCount = ArtifactDerivation.derive(turnItems: items[turnStart..<end], turn: number, cwd: cwd).count
            }
            found[key] = turn
            if isNewest { newestKey = key }
        }

        for (index, item) in items.enumerated() {
            switch item {
            case .user:
                close(isNewest: false, at: index)
                number += 1
                turnStart = index
            case let .assistant(message):
                let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isStreaming, !text.isEmpty else { continue }
                texts.append(text)
                final = message
            case .reasoning, .tool, .notice:
                break
            }
        }
        close(isNewest: true, at: items.count)
        if let newestKey { found[newestKey]?.isLast = true }
        return found
    }
}
