import Foundation
import HermesChat
import HermesCore
import HermesMarkdownUI

/// The action row under a finished assistant turn (Desktop's turn footer): Branch, Copy, Regenerate and a "…" menu.
/// A turn is everything between two user messages; the row sits under the turn's last assistant bubble.
nonisolated struct TurnActions: Identifiable, Hashable {
    /// Stable across re-keying (the first id of the final bubble).
    var id: String
    /// The transcript item of the final bubble (its current id: regenerate and branch address the transcript, not the row).
    var itemID: String
    /// The server row of the final bubble (`row-N`), when it is persisted.
    var rowID: Int?
    /// The newest turn: its row is always shown; the rows of earlier turns show once the user taps the turn.
    var isLast: Bool
    /// The turn's number: how many user messages the chat holds up to and including the one that started it.
    var number = 0
    /// How many artifacts the turn made or was given (files, pictures, code, pages, attachments). Known in the row's first
    /// frame: it is derived with the row (only for the rows that show), not when the button is drawn.
    var artifactCount = 0
    /// The turn's last bubble still streams: the row only holds its space (invisible, inert) so that finishing the reply
    /// fades the icons in without moving the transcript.
    var isPending = false

    /// The final bubble of every finished turn, keyed by its item id. `isRunning`: the newest turn is still going, so it
    /// has no row yet (and an earlier bubble of a running turn is never final). A bubble that streams or has no text has
    /// none either. `revealed` are the turn row ids the user opened; with the newest turn they are the rows that show, so
    /// only their artifacts are counted (`cwd`: the chat's folder). `cache` remembers finished turns between calls, so
    /// only a turn that changed is worked out again.
    static func collect(
        items: [TranscriptItem],
        isRunning: Bool,
        aliases: [String: String] = [:],
        revealed: Set<String> = [],
        cwd: String? = nil,
        cache: TurnActionsCache = TurnActionsCache()
    ) -> [String: Self] {
        cache.collect(items: items, isRunning: isRunning, aliases: aliases, revealed: revealed, cwd: cwd)
    }

    /// The text of the turn that ends with the bubble `itemID`: every settled assistant bubble from the turn's user message
    /// to that bubble, in order, separated by a blank line. Worked out when Copy or Share is tapped, never per streamed batch.
    static func text(endingAt itemID: String, in items: [TranscriptItem]) -> String {
        guard let end = items.lastIndex(where: { $0.id == itemID }) else { return "" }
        var start = end
        while start > 0, !items[start].isUserMessage { start -= 1 }
        return items[start...end].compactMap { item -> String? in
            guard case let .assistant(message) = item, isSettled(message) else { return nil }
            return message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }.joined(separator: "\n\n")
    }

    /// A bubble that is done and says something (a streaming or blank one is never the end of a turn).
    fileprivate static func isSettled(_ message: AssistantMessage) -> Bool {
        !message.isStreaming && message.text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}

private extension TranscriptItem {
    nonisolated var isUserMessage: Bool {
        if case .user = self { true } else { false }
    }
}

/// What `TurnActions.collect` remembers of each finished turn: the items it was made from and what was worked out from
/// them. A finished turn cannot change while a later one streams, so a batch compares the turn's items with the remembered
/// copy (the strings and payloads are shared, so equal ones compare in constant time) and reuses the answer; only a turn
/// that differs, the newest one in practice, is worked out again. Used on the main actor only.
nonisolated final class TurnActionsCache {
    private struct Entry {
        var items: [TranscriptItem]
        var id: String
        var number: Int
        var cwd: String?
        /// Counted only for a row that shows (the newest turn, a revealed one): deriving artifacts is the expensive part.
        var artifactCount: Int?
    }

    private var entries: [String: Entry] = [:]
    /// How many times a turn's artifacts were derived (the tests prove a finished turn is not worked out again).
    private(set) var derivations = 0

    func collect(
        items: [TranscriptItem],
        isRunning: Bool,
        aliases: [String: String],
        revealed: Set<String>,
        cwd: String?
    ) -> [String: TurnActions] {
        var found: [String: TurnActions] = [:]
        var kept: [String: Entry] = [:]
        var finalID: String?
        var newestKey: String?
        var number = 0
        var turnStart = 0

        func close(isNewest: Bool, at end: Int) {
            defer { finalID = nil }
            guard let key = finalID, !isNewest || !isRunning else { return }
            let id = "turn-\(aliases[key] ?? key)"
            let turnItems = items[turnStart..<end]
            var entry: Entry
            if let remembered = entries[key], remembered.number == number, remembered.id == id, remembered.cwd == cwd,
               remembered.items.elementsEqual(turnItems) {
                entry = remembered
            } else {
                entry = Entry(items: Array(turnItems), id: id, number: number, cwd: cwd)
            }
            var turn = TurnActions(id: id, itemID: key, rowID: ChatViewModel.rowID(fromItemID: key), isLast: false)
            turn.number = number
            if isNewest || revealed.contains(id) {
                if entry.artifactCount == nil {
                    derivations += 1
                    entry.artifactCount = ArtifactDerivation.derive(
                        turnItems: turnItems, turn: number, cwd: cwd, parse: MarkdownBlocks.cached
                    ).count
                }
                turn.artifactCount = entry.artifactCount ?? 0
            }
            kept[key] = entry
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
                if TurnActions.isSettled(message) { finalID = message.id }
            case .reasoning, .tool, .notice:
                break
            }
        }
        close(isNewest: true, at: items.count)
        if let newestKey { found[newestKey]?.isLast = true }
        entries = kept
        return found
    }
}
