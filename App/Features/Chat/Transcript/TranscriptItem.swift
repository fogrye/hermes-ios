import Foundation
import HermesChat
import HermesMarkdown
import HermesMarkdownUI

/// What one cell of the transcript shows: the entry (a chat row or one Markdown block of a reply) together with the state its
/// view reads, so two items are equal exactly when their cells would draw the same. The controller diffs these to reconfigure
/// only the cells whose item changed.
nonisolated struct TranscriptCellItem: Identifiable, Equatable {
    enum Content: Equatable {
        case row(
            ChatRow, expansion: Set<String>, isAnswering: Bool, offersRetry: Bool, animatesIn: Bool, canRewind: Bool
        )
        /// A Markdown block of reply `messageID` (`nil` for a reply with no text yet); `fadesIn`: the reply's first block
        /// of a reply that arrived after the chat was loaded.
        case block(messageID: String, block: MarkdownBlock?, isStreaming: Bool, isLast: Bool, fadesIn: Bool)
        /// The shimmering "Thinking" line under the newest row, with the working indicator the user picked before it.
        case status(text: String, startedAt: Date?, indicator: WorkingIndicatorStyle, pill: Bool)
        /// A row of a group chat (`RoomCell`); the transcript of a room is this controller too, so a send follows the end the
        /// same way. `RoomCellContext` (names, faces, actions) is the same for the life of the screen and never compared.
        case room(RoomCell, RoomCellContext)
    }

    let id: String
    /// Space above the item (the lazy rows of old carried it the same way: blocks of one reply sit closer together).
    let gap: CGFloat
    var join = CardJoin.none
    let content: Content

    nonisolated static let statusID = "transcript.status"
}

extension TranscriptCellItem {
    /// Whether the cell can get shorter when it shows `new` instead of `self`: a streaming reasoning block that ends (the
    /// live preview goes, only the "Thought for 4s" line stays), a tool group that folds, a row that changes by anything
    /// else. Never a block of a reply, the status line, a group chat row or reasoning that is still streaming: their text only grows.
    func mayShorten(to new: Self) -> Bool {
        switch (content, new.content) {
        case (.block, _), (_, .block), (.status, _), (_, .status), (.room, _), (_, .room):
            false
        case let (.row(.reasoning(before), _, _, _, _, _), .row(.reasoning(after), _, _, _, _, _)):
            !(before.isStreaming && after.isStreaming)
        default:
            true
        }
    }
}

nonisolated struct TranscriptStatus: Equatable {
    var text: String
    var startedAt: Date?
    var indicator: WorkingIndicatorStyle = .off
    /// "Waiting on 2 agents": drawn as a pill under the delegation card.
    var pill = false
}

extension TranscriptCellItem {
    /// The items of `entries`, in order, plus the status line when there is one.
    static func items(
        entries: [TranscriptEntry],
        presentation: RowPresentation,
        answeringIDs: Set<String>,
        retryID: String?,
        canRewind: Bool,
        status: TranscriptStatus?
    ) -> [Self] {
        var items: [Self] = []
        items.reserveCapacity(entries.count + 1)
        let fresh = presentation.freshIDs
        for entry in entries {
            switch entry.content {
            case let .row(row):
                let isAnswering: Bool = if !answeringIDs.isEmpty, case let .request(request) = row {
                    answeringIDs.contains(request.id)
                } else {
                    false
                }
                items.append(Self(
                    id: entry.id, gap: entry.gap, join: entry.join,
                    content: .row(
                        row, expansion: presentation.expansion(of: row), isAnswering: isAnswering,
                        offersRetry: row.id == retryID, animatesIn: fresh.contains(row.id), canRewind: canRewind
                    )
                ))
            case let .block(messageID, _, block, isStreaming, isLast):
                items.append(Self(
                    id: entry.id, gap: entry.gap,
                    content: .block(
                        messageID: messageID, block: block, isStreaming: isStreaming, isLast: isLast,
                        fadesIn: entry.isReplyStart && fresh.contains(messageID)
                    )
                ))
            }
        }
        if let status {
            items.append(Self(
                id: statusID, gap: items.isEmpty ? 0 : TranscriptEntry.rowGap,
                content: .status(text: status.text, startedAt: status.startedAt, indicator: status.indicator, pill: status.pill)
            ))
        }
        return items
    }
}
