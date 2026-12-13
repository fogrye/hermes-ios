import HermesChat
import HermesCore
import SwiftUI

/// The intents the transcript rows can trigger (the rows never see the view model, so they re-render only on their own data).
struct ChatRowActions {
    var toggle: (String) -> Void
    /// Opens a file a message carries (a picture or a chip) in the file viewer; told which message it is in.
    var openAttachment: (MessageAttachment, String) -> Void
    var retryMessage: (String) -> Void
    var retryTurn: () -> Void
    var editMessage: (String) -> Void
    var regenerate: (String) -> Void
    var answerApproval: (ApprovalRequest, ApprovalChoice) -> Void
    var dismissSide: (String) -> Void
    /// A tap on a delegate agent's row (the detail sheet; nothing opens it yet).
    var openAgent: (DelegateAgent) -> Void = { _ in }
    var branchTurn: (TurnActions) -> Void
    /// The text of the turn that ends with this item (Copy and Share), worked out on the tap.
    var turnText: (String) -> String
    /// Opens the artifacts of the turn with this number.
    var showArtifacts: (Int) -> Void
    /// Reads the turn aloud; nil when the server has no voice support (the row then hides the button).
    var readAloud: ((String) -> Void)?
    /// The item being read aloud now; read in the row's body so only the rows that show it re-render.
    var readingAloudItemID: () -> String? = { nil }
    var retrySide: (String) -> Void
    var answerClarify: (ClarifyRequest, [String: String]?) -> Void
    var answerConnection: (ConnectionRequest, ConnectionAnswer) -> Void = { _, _ in }
    var answerInput: (InputRequest, String) -> Void = { _, _ in }
    var answerOther: (OtherRequest, String?) -> Void = { _, _ in }
    let images: MediaImageLoader
    /// The clarify card's title, worked out when the transcript is built (see `ChatTranscriptView.clarifyTitle`).
    var clarifyTitle = ClarifyCard.defaultTitle
    /// The approval card's title ("<Agent> wants to run"), worked out the same way.
    var approvalTitle = ApprovalCard.defaultTitle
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
    /// The chat is idle and loaded: Edit & Resend and Regenerate are on offer.
    let canRewind: Bool
    /// The half of a shared reasoning + tools card this row draws.
    var join = CardJoin.none
    let actions: ChatRowActions

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.expansion == rhs.expansion && lhs.isAnswering == rhs.isAnswering
            && lhs.offersRetry == rhs.offersRetry && lhs.animatesIn == rhs.animatesIn && lhs.canRewind == rhs.canRewind
            && lhs.join == rhs.join
    }

    var body: some View {
        rowView.fadesIn(active: animatesIn)
    }

    @ViewBuilder
    private var rowView: some View {
        switch row {
        case let .user(message):
            UserMessageRow(
                message: message, images: actions.images, onOpenAttachment: { actions.openAttachment($0, message.id) },
                onRetry: { actions.retryMessage(message.id) },
                canRewind: canRewind, onEdit: { actions.editMessage(message.id) }
            )
            .equatable()
        case .assistant:
            // A reply is laid out block by block (`TranscriptEntry`, `AssistantBlockRow`), never as one row.
            EmptyView()
        case let .reasoning(block):
            ReasoningRow(block: block, isExpanded: expansion.contains(block.id), join: join, onToggle: { actions.toggle(block.id) })
                .equatable()
        case let .tools(id, tools):
            if tools.count > 2 {
                ToolGroupRow(rowID: id, tools: tools, expanded: expansion, join: join, onToggle: actions.toggle)
                    .equatable()
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ForEach(tools) { tool in
                        ToolRow(
                            tool: tool, isExpanded: expansion.contains(tool.id), onToggle: { actions.toggle(tool.id) },
                            join: tool.id == tools.first?.id ? join : .none
                        )
                            .equatable()
                    }
                }
            }
        case let .notice(notice):
            NoticeRow(notice: notice, canRetry: offersRetry, onRetry: actions.retryTurn).equatable()
        case .stopped:
            StoppedNote()
        case let .request(.approval(request)):
            let moreKey = RowPresentation.approvalMoreKey(request.id)
            ApprovalCard(
                request: request, isAnswering: isAnswering, title: actions.approvalTitle,
                isExpanded: expansion.contains(moreKey), onToggle: { actions.toggle(moreKey) },
                onAnswer: { actions.answerApproval(request, $0) }
            )
            .equatable()
        case let .request(.clarify(request)):
            ClarifyCard(
                request: request, isAnswering: isAnswering, title: actions.clarifyTitle,
                onAnswer: { actions.answerClarify(request, $0) }
            )
            .equatable()
        case let .request(.connection(request)):
            ConnectionCard(
                request: request, expansion: expansion, onToggle: actions.toggle,
                onAnswer: { actions.answerConnection(request, $0) }
            )
            .equatable()
        case let .request(.input(request)):
            InputCard(request: request, isAnswering: isAnswering, onAnswer: { actions.answerInput(request, $0) })
                .equatable()
        case let .request(.other(request)):
            OtherRequestCard(request: request, isAnswering: isAnswering, onAnswer: { actions.answerOther(request, $0) })
                .equatable()
        case let .answered(note):
            AnsweredNote(note: note)
        case let .turn(turn):
            TurnActionsRow(
                turn: turn, canRewind: canRewind, text: { actions.turnText(turn.itemID) }, onBranch: { actions.branchTurn(turn) },
                onRegenerate: { actions.regenerate(turn.itemID) },
                onReadAloud: actions.readAloud.map { readAloud in { readAloud(turn.itemID) } },
                isReadingAloud: actions.readingAloudItemID() == turn.itemID,
                onArtifacts: { actions.showArtifacts(turn.number) }
            )
            .equatable()
        case let .agents(group):
            SubagentCard(group: group, expansion: expansion, onToggle: actions.toggle, onOpen: actions.openAgent)
                .equatable()
        case let .side(task):
            SideTaskCard(task: task, onDismiss: { actions.dismissSide(task.id) }, onRetry: { actions.retrySide(task.id) })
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
