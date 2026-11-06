import HermesChat
import SwiftUI

/// Full-width assistant text rendered as Markdown (no bubble).
struct AssistantMessageRow: View, Equatable {
    let message: AssistantMessage
    let onSelectText: (SelectableText) -> Void
    var canRewind = false
    var onRegenerate: () -> Void = {}

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.canRewind == rhs.canRewind
    }

    var body: some View {
        MarkdownText(text: message.text, isStreaming: message.isStreaming)
            .equatable()
            .contentShape(.rect)
            .messageMenu(
                text: message.text, title: "Message",
                actions: [
                    MessageMenuAction(
                        title: "Regenerate", systemImage: "arrow.clockwise", identifier: "chat.message.regenerate",
                        isEnabled: canRewind && !message.isStreaming, perform: onRegenerate
                    ),
                ],
                select: onSelectText
            )
            .accessibilityIdentifier("chat.message.assistant")
    }
}
