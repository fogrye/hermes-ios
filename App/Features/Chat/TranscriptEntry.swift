import CoreGraphics
import HermesChat
import HermesMarkdown
import HermesMarkdownUI

/// One unit the transcript's collection view shows and measures: a chat row, or one Markdown block of a reply.
///
/// A reply of 100 paragraphs, a table and two code blocks is thousands of points tall. As one row its height estimate would
/// swing by tens of thousands of points (the average of the rows measured so far, with a few giants among rows of 50 pt),
/// and a cell that tall is measured, laid out and redrawn as a whole on every streamed batch. Cut into blocks, every entry is
/// a few hundred points at most, the estimate stays close to what is measured, and only the blocks on screen get a cell.
/// Which half of a shared reasoning + tools card a row draws (see `TranscriptEntry.join`).
nonisolated enum CardJoin: Equatable {
    case none, top, bottom
}

nonisolated struct TranscriptEntry: Identifiable, Equatable {
    enum Content: Equatable {
        case row(ChatRow)
        /// Block `index` of reply `messageID`; `nil` for a reply that has no text yet (it takes no height). `isLast`: the
        /// reply's final block, the only one whose code fence can still be open while the reply streams.
        case block(messageID: String, index: Int, block: MarkdownBlock?, isStreaming: Bool, isLast: Bool)
    }

    let id: String
    let content: Content
    /// Space between the previous entry and this one: the transcript itself adds none, so that blocks of one reply sit
    /// closer together than separate rows.
    let gap: CGFloat
    /// A reasoning row directly followed by a tool row of the turn is drawn as the top half of one card, the tool row as its bottom.
    var join = CardJoin.none

    /// Space between two rows of the transcript, and between a reply and what follows it.
    nonisolated static let rowGap = Theme.Spacing.l
    /// Space between two blocks of one reply.
    nonisolated static let blockGap = MarkdownStyle.message.spacingBetweenBlocks

    /// The first (or only) entry of a reply, which carries its identity (fade-in, tap target).
    var isReplyStart: Bool {
        if case let .block(_, index, _, _, _) = content { index == 0 } else { false }
    }

    /// The reply (or row) the entry belongs to: what the tap on it and its fresh state refer to.
    var ownerID: String {
        if case let .block(messageID, _, _, _, _) = content { messageID } else { id }
    }

    static func blockID(of messageID: String, at index: Int) -> String {
        "\(messageID)#\(index)"
    }

    /// The entries of `rows`, in order. A reply becomes one entry per block (`replies` holds the cut), every other row is
    /// one entry.
    static func entries(of rows: [ChatRow], replies: ReplyBlocks) -> [Self] {
        var entries: [Self] = []
        entries.reserveCapacity(rows.count)
        var joinsPrevious = false
        for (index, row) in rows.enumerated() {
            // "Response stopped" is a line of the reply above it, not a row of its own: it sits as close as two blocks of the reply.
            var gap = entries.isEmpty ? 0 : rowGap
            if case .stopped = row, !entries.isEmpty { gap = blockGap }
            guard case let .assistant(message) = row else {
                var join = CardJoin.none
                if joinsPrevious {
                    join = .bottom
                } else if case .reasoning = row, index + 1 < rows.count, case .tools = rows[index + 1] {
                    join = .top
                }
                joinsPrevious = join == .top
                entries.append(Self(id: row.id, content: .row(row), gap: join == .bottom ? 0 : gap, join: join))
                continue
            }
            joinsPrevious = false
            let blocks = replies.blocks(of: message)
            if blocks.isEmpty {
                entries.append(Self(
                    id: blockID(of: message.id, at: 0),
                    content: .block(messageID: message.id, index: 0, block: nil, isStreaming: message.isStreaming, isLast: true),
                    gap: gap
                ))
                continue
            }
            for (index, block) in blocks.enumerated() {
                entries.append(Self(
                    id: blockID(of: message.id, at: index),
                    content: .block(
                        messageID: message.id, index: index, block: block, isStreaming: message.isStreaming,
                        isLast: index == blocks.count - 1
                    ),
                    gap: index == 0 ? gap : blockGap
                ))
            }
        }
        return entries
    }
}

/// The Markdown blocks of the replies of the rendered window, remembered per reply so that a batch of streamed text
/// re-parses only the reply that grew (and a refreshed history, whose texts equal the ones shown, parses nothing).
/// Used on the main actor only.
nonisolated final class ReplyBlocks {
    private struct Cut {
        var text: String
        var blocks: [MarkdownBlock]
    }

    private var cuts: [String: Cut] = [:]

    func blocks(of message: AssistantMessage) -> [MarkdownBlock] {
        if let cut = cuts[message.id], cut.text == message.text { return cut.blocks }
        // A reply that is still growing is parsed per batch and never fills the shared cache with its prefixes.
        let blocks = message.isStreaming ? MarkdownParser.parse(message.text) : MarkdownBlocks.cached(message.text)
        cuts[message.id] = Cut(text: message.text, blocks: blocks)
        return blocks
    }

    /// Forgets the replies that are no longer in the window.
    func retain(only ids: Set<String>) {
        guard cuts.count > ids.count else { return }
        cuts = cuts.filter { ids.contains($0.key) }
    }
}
