import HermesChat
import SwiftUI

/// Full-width assistant text rendered as Markdown (no bubble).
struct AssistantMessageRow: View, Equatable {
    let message: AssistantMessage
    let onSelectText: (SelectableText) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message
    }

    var body: some View {
        MarkdownText(text: message.text, isStreaming: message.isStreaming)
            .equatable()
            .contentShape(.rect)
            .messageMenu(text: message.text, title: "Message", select: onSelectText)
            .accessibilityIdentifier("chat.message.assistant")
    }
}
