import HermesChat
import HermesCore
import SwiftUI

/// The intents the transcript rows can trigger (the rows never see the view model, so they re-render only on their own data).
struct ChatRowActions {
    var toggle: (String) -> Void
    var openImage: (MessageAttachment) -> Void
    var retryMessage: (String) -> Void
    var retryTurn: () -> Void
    var editMessage: (String) -> Void
    var regenerate: (String) -> Void
    var answerApproval: (ApprovalRequest, ApprovalChoice) -> Void
    var dismissSide: (String) -> Void
    var branchTurn: (TurnActions) -> Void
    var retrySide: (String) -> Void
    var answerClarify: (ClarifyRequest, [String: String]?) -> Void
    var selectText: (SelectableText) -> Void
    /// The message a send is landing reports where its top is, in transcript content coordinates.
    var landingTopChanged: (CGFloat) -> Void
    let images: MediaImageLoader
}

/// Chooses the view of one transcript row. Equatable on the row's own inputs, so streaming deltas and disclosure toggles
/// only re-render the rows that changed.
struct ChatRowView: View, Equatable {
    let row: ChatRow
    /// The expanded ids among the ones this row owns.
    let expansion: Set<String>
    let isAnswering: Bool
    /// The newest error notice offers Retry.
    let offersRetry: Bool
    /// The row appeared after the chat was loaded: it fades in.
    let animatesIn: Bool
    /// A send is landing this message at the top of the viewport: it reports its position.
    let isLanding: Bool
    /// The chat is idle and loaded: Edit & Resend and Regenerate are on offer.
    let canRewind: Bool
    let actions: ChatRowActions

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.expansion == rhs.expansion && lhs.isAnswering == rhs.isAnswering
            && lhs.offersRetry == rhs.offersRetry && lhs.animatesIn == rhs.animatesIn && lhs.isLanding == rhs.isLanding
            && lhs.canRewind == rhs.canRewind
    }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        rowView
            .fadesIn(active: animatesIn)
            .background {
                if isLanding {
                    Color.clear.onGeometryChange(for: CGFloat.self) { [displayScale] in
                        ScrollExtent.snap($0.frame(in: .named(ChatTranscriptView.contentSpace)).minY, displayScale)
                    } action: { actions.landingTopChanged($0) }
                }
            }
    }

    @ViewBuilder
    private var rowView: some View {
        switch row {
        case let .user(message):
            UserMessageRow(
                message: message, images: actions.images, onOpenImage: actions.openImage,
                onRetry: { actions.retryMessage(message.id) }, onSelectText: actions.selectText,
                canRewind: canRewind, onEdit: { actions.editMessage(message.id) }
            )
            .equatable()
        case let .assistant(message):
            AssistantMessageRow(
                message: message, onSelectText: actions.selectText, canRewind: canRewind,
                onRegenerate: { actions.regenerate(message.id) }
            )
            .equatable()
            .onTapGesture { actions.toggle("turn-\(message.id)") }
        case let .reasoning(block):
            ReasoningRow(
                block: block, isExpanded: expansion.contains(block.id), onToggle: { actions.toggle(block.id) },
                onSelectText: actions.selectText
            )
            .equatable()
        case let .tools(id, tools):
            if tools.count > 2 {
                ToolGroupRow(
                    rowID: id, tools: tools, expanded: expansion, onToggle: actions.toggle, onSelectText: actions.selectText
                )
                .equatable()
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ForEach(tools) { tool in
                        ToolRow(
                            tool: tool, isExpanded: expansion.contains(tool.id), onToggle: { actions.toggle(tool.id) },
                            onSelectText: actions.selectText
                        )
                        .equatable()
                    }
                }
            }
        case let .notice(notice):
            NoticeRow(notice: notice, canRetry: offersRetry, onRetry: actions.retryTurn).equatable()
        case let .request(.approval(request)):
            ApprovalCard(request: request, isAnswering: isAnswering, onAnswer: { actions.answerApproval(request, $0) }).equatable()
        case let .request(.clarify(request)):
            ClarifyCard(request: request, isAnswering: isAnswering, onAnswer: { actions.answerClarify(request, $0) }).equatable()
        case let .answered(note):
            AnsweredNote(note: note)
        case let .turn(turn):
            TurnActionsRow(
                turn: turn, canRewind: canRewind, onBranch: { actions.branchTurn(turn) },
                onRegenerate: { actions.regenerate(turn.itemID) }, onSelectText: actions.selectText
            )
            .equatable()
        case let .side(task):
            SideTaskCard(
                task: task, onDismiss: { actions.dismissSide(task.id) }, onRetry: { actions.retrySide(task.id) },
                onSelectText: actions.selectText
            )
            .equatable()
        }
    }
}

/// A row that appears after the chat loaded fades (and rises a few points) into place by animating itself, so the
/// scrolling stack around it never runs an animation.
private struct FadesIn: ViewModifier {
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(!isActive || shown ? 1 : 0)
            .offset(y: !isActive || shown || reduceMotion ? 0 : 8)
            .onAppear {
                guard isActive, !shown else { return }
                withAnimation(.smooth(duration: 0.25)) { shown = true }
            }
            // Whatever happens to the transition, a row never stays invisible.
            .task(id: isActive) {
                guard isActive else { return }
                try? await Task.sleep(for: .milliseconds(700))
                shown = true
            }
    }
}

extension View {
    func fadesIn(active: Bool = true) -> some View {
        modifier(FadesIn(isActive: active))
    }
}
