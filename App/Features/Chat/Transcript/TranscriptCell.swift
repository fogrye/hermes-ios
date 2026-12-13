import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// The environment values the transcript's rows read. A hosting cell does not inherit the SwiftUI environment of the
/// screen, so the chat screen hands these over and every cell sets them again. Equal when nothing a row would draw
/// differently changed (the files linker and the Markdown file links compare by folder, the closures follow the model
/// weakly), so a screen that is re-evaluated does not reconfigure every cell.
///
/// Like everything put into an environment this must not capture the screen or its model: only bindings, values and weak
/// references.
struct TranscriptEnvironment: Equatable {
    var openURL: OpenURLAction
    var showToast: ShowToastAction
    var markdownMedia: (any MarkdownMediaProviding)?
    var markdownFiles: MarkdownFileLinks?
    var chatFiles: ChatFileLinker?
    var canvasResolver: CanvasResolver?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.markdownMedia === rhs.markdownMedia && lhs.markdownFiles == rhs.markdownFiles && lhs.chatFiles == rhs.chatFiles
            && lhs.canvasResolver === rhs.canvasResolver
    }
}

extension View {
    func transcriptEnvironment(_ environment: TranscriptEnvironment) -> some View {
        self
            .tint(Theme.signalInk)
            .environment(\.openURL, environment.openURL)
            .environment(\.showToast, environment.showToast)
            .environment(\.markdownMedia, environment.markdownMedia)
            .environment(\.markdownFiles, environment.markdownFiles)
            .environment(\.chatFiles, environment.chatFiles)
            .environment(\.canvasResolver, environment.canvasResolver)
    }
}

/// The view of one transcript cell (what the old lazy stack drew for one entry): a chat row, one Markdown block of a reply,
/// the status line or a row of a group chat. It sees only its item and the row actions, never the view model. A group chat
/// has no `ChatRowActions` (its rows carry their own, `RoomCellContext`).
struct TranscriptCellContent: View {
    let item: TranscriptCellItem
    let actions: ChatRowActions?
    /// A tap on any block of a reply shows or hides the actions under it.
    let toggleTurn: (String) -> Void
    /// The item may fade in. False for an item that was on screen before (a cell reused for it as the reader scrolls back):
    /// a row that has appeared once never fades in again.
    var fades = true

    var body: some View {
        content
            .padding(.top, item.gap)
            .padding(.horizontal, Theme.Spacing.l)
            .frame(maxWidth: Theme.Layout.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            // While a disclosure animates, the cell is taller (opening) or shorter (closing) than its content for a few
            // frames: the content keeps its own height and its top edge, instead of being centred in the cell.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var content: some View {
        switch item.content {
        case let .row(row, expansion, isAnswering, offersRetry, animatesIn, canRewind):
            if let actions {
                ChatRowView(
                    row: row, expansion: expansion, isAnswering: isAnswering, offersRetry: offersRetry,
                    animatesIn: animatesIn && fades, canRewind: canRewind, join: item.join, actions: actions
                )
                .equatable()
            }
        case let .block(messageID, block, isStreaming, isLast, fadesIn):
            // The reply fades in with its first block; the blocks that follow while it streams just grow it.
            AssistantBlockRow(block: block, messageID: messageID, isStreaming: isStreaming, isLast: isLast)
                .equatable()
                .contentShape(.rect)
                .onTapGesture { toggleTurn("turn-\(messageID)") }
                .fadesIn(active: fadesIn && fades)
        case let .status(text, startedAt, indicator, pill):
            Group {
                if pill {
                    AgentWaitingLine(text: text, startedAt: startedAt)
                } else {
                    StatusLine(text: text, startedAt: startedAt, indicator: indicator)
                }
            }
            .fadesIn(active: fades)
        case let .room(cell, context):
            RoomCellView(cell: cell, context: context)
        }
    }
}
