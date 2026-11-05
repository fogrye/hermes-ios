import HermesChat
import SwiftUI

/// Full-width assistant text rendered as Markdown (no bubble).
struct AssistantMessageRow: View, Equatable {
    let message: AssistantMessage

    var body: some View {
        MarkdownText(text: message.text, isStreaming: message.isStreaming)
            .equatable()
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
            }
            .accessibilityIdentifier("chat.message.assistant")
    }
}
