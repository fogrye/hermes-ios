import HermesChat
import HermesCore
import SwiftUI

/// Chooses the view of one transcript row. Equatable on the row value so streaming deltas only re-render the rows that changed.
struct ChatRowView: View, Equatable {
    let row: ChatRow
    let model: ChatViewModel
    /// The newest error notice offers Retry.
    let offersRetry: Bool
    let onOpenImage: (MessageAttachment) -> Void

    nonisolated static func == (lhs: ChatRowView, rhs: ChatRowView) -> Bool {
        lhs.row == rhs.row && lhs.offersRetry == rhs.offersRetry
    }

    var body: some View {
        switch row {
        case let .user(message):
            UserMessageRow(
                message: message, images: model.images, onOpenImage: onOpenImage,
                onRetry: { model.retry(messageID: message.id) }
            )
            .equatable()
        case let .assistant(message):
            AssistantMessageRow(message: message).equatable()
        case let .reasoning(block):
            ReasoningRow(
                block: block, isExpanded: model.isExpanded(block.id),
                onToggle: { withAnimation(.smooth(duration: 0.25)) { model.toggleExpanded(block.id) } }
            )
            .equatable()
        case let .tools(id, tools):
            if tools.count > 2 {
                ToolGroupRow(
                    rowID: id, tools: tools, isExpanded: model.isExpanded(id),
                    onToggle: { withAnimation(.smooth(duration: 0.25)) { model.toggleExpanded(id) } },
                    isToolExpanded: { model.isExpanded($0) },
                    onToggleTool: { toolID in withAnimation(.smooth(duration: 0.25)) { model.toggleExpanded(toolID) } }
                )
                .equatable()
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ForEach(tools) { tool in
                        ToolRow(
                            tool: tool, isExpanded: model.isExpanded(tool.id),
                            onToggle: { withAnimation(.smooth(duration: 0.25)) { model.toggleExpanded(tool.id) } }
                        )
                        .equatable()
                    }
                }
            }
        case let .notice(notice):
            NoticeRow(notice: notice, canRetry: offersRetry, onRetry: { model.retryLastTurn() }).equatable()
        case let .request(.approval(request)):
            ApprovalCard(
                request: request, isAnswering: model.answeringRequestIDs.contains(request.id),
                onAnswer: { model.answer(request, choice: $0) }
            )
            .equatable()
        case let .request(.clarify(request)):
            ClarifyCard(
                request: request, isAnswering: model.answeringRequestIDs.contains(request.id),
                onAnswer: { model.answer(request, answers: $0) }
            )
            .equatable()
        case let .answered(note):
            AnsweredNote(note: note)
        }
    }
}
