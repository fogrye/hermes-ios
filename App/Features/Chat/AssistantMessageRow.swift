import HermesChat
import SwiftUI

/// Full-width assistant text rendered as Markdown (no bubble). A long press selects the text in place; the message's
/// actions (Copy, Regenerate, Branch, Share) are the turn row under it.
struct AssistantMessageRow: View, Equatable {
    let message: AssistantMessage

    var body: some View {
        MarkdownText(text: message.text, isStreaming: message.isStreaming)
            .equatable()
            .accessibilityIdentifier("chat.message.assistant")
    }
}
