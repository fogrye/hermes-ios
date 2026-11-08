import HermesMarkdown
import HermesMarkdownUI
import SwiftUI

/// One Markdown block of an assistant reply, full width, no bubble (see `TranscriptEntry`: the transcript lays a reply out
/// block by block). A long press selects the text in place; the message's actions (Copy, Regenerate, Branch, Share) are the
/// turn row under it.
struct AssistantBlockRow: View, Equatable {
    /// `nil` for a reply that has no text yet: it takes no height.
    let block: MarkdownBlock?
    /// The reply is still receiving text: its blocks are not selectable (they change under the selection).
    let isStreaming: Bool
    /// The reply's final block: while the reply streams, its code fence may still be open.
    let isLast: Bool

    var body: some View {
        if let block {
            MarkdownBlockRow(block: block, selectable: !isStreaming, endsText: isLast)
                .accessibilityIdentifier("chat.message.assistant")
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
        }
    }
}
