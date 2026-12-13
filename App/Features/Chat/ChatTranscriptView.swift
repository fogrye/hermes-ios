import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// The scrolling transcript: rows, following the end, landing a sent message at the top, paging in older rows. A view of
/// its own so that the screen's chrome (toolbar, composer, alerts) does not re-evaluate with every streamed batch.
///
/// SwiftUI owns what is around the list (the skeleton, the failure, the empty placeholder, the jump button); the list is a
/// bottom-anchored `UICollectionView` (`TranscriptViewController`) that owns the scroll model.
struct ChatTranscriptView: View {
    let model: ChatViewModel

    @Environment(\.openURL) private var openURL
    @Environment(\.showToast) private var showToast
    @Environment(\.markdownMedia) private var markdownMedia
    @Environment(\.markdownFiles) private var markdownFiles
    @Environment(\.chatFiles) private var chatFiles
    @Environment(\.canvasResolver) private var canvasResolver
    @Environment(\.botsDirectory) private var botsDirectory
    /// What the collection reports back: the jump button's state. A reference type that drives only the button.
    @State private var scroll = TranscriptScrollState()

    var body: some View {
        let rows = model.rows
        content(rows, hasEarlier: model.hasEarlierRows)
            .overlay {
                JumpButtonLayer(
                    isShown: ChatFollowRule.showsJumpButton(hasContentBelow: scroll.hasContentBelow, isFollowing: scroll.isFollowing)
                        && !rows.isEmpty,
                    isStreaming: model.isRunning, hasNewCard: scroll.hasNewCard
                ) { scroll.jumpToBottom() }
            }
            .onChange(of: model.voice.readAloud?.errorMessage) { _, message in
                guard let message else { return }
                showToast(.error(message))
                model.voice.readAloud?.errorMessage = nil
            }
    }

    // MARK: Transcript

    @ViewBuilder
    private func content(_ rows: [ChatRow], hasEarlier: Bool) -> some View {
        // Skeleton → transcript (and failure → transcript) crossfade; only the transcript area changes, the navigation
        // bar and the composer stay put. A chat that opens from the cache never shows a skeleton.
        Group {
            switch model.phase {
            case _ where rows.isEmpty && model.isUnavailableOffline:
                ContentUnavailableView {
                    Label("Not available offline", systemImage: "wifi.slash")
                } description: {
                    Text("This chat isn't saved on this device. It opens when Hermes is reachable again.")
                }
                .accessibilityIdentifier("chat.offline")
                .transition(.opacity)
            case .failed(let message) where rows.isEmpty:
                ContentUnavailableView {
                    Label("Couldn't open chat", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await model.attach() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("chat.reload")
                }
                .transition(.opacity)
            case .loading where rows.isEmpty:
                TranscriptSkeleton().transition(.opacity)
            default:
                transcript(rows, hasEarlier: hasEarlier).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: contentKind(rows))
    }

    private func contentKind(_ rows: [ChatRow]) -> Int {
        switch model.phase {
        case _ where rows.isEmpty && model.isUnavailableOffline: 3
        case .failed where rows.isEmpty: 1
        case .loading where rows.isEmpty: 0
        default: 2
        }
    }

    private func transcript(_ rows: [ChatRow], hasEarlier: Bool) -> some View {
        let status = model.showsStatusLine
            ? TranscriptStatus(
                text: model.statusLabel, startedAt: model.statusStartedAt, indicator: model.workingIndicator, pill: model.isWaitingOnAgents
            ) : nil
        let items = TranscriptCellItem.items(
            entries: model.entries, presentation: model.presentation, answeringIDs: model.answeringRequestIDs,
            retryID: retryNoticeID(in: rows), canRewind: model.canRewind, status: status
        )
        let environment = TranscriptEnvironment(
            openURL: openURL, showToast: showToast, markdownMedia: markdownMedia, markdownFiles: markdownFiles,
            chatFiles: chatFiles, canvasResolver: canvasResolver
        )
        let sendCount = model.sendCount
        let sendKind = model.sendKind
        let newestRequestRowID = model.newestRequestRowID
        let sideCardCount = model.sideCardCount
        let jump = model.jumpRequest
        let replyStartID = model.presentation.replyStartEntryID
        let turnCount = model.turnCount
        let actions = actions
        let toggleTurn = toggleTurn
        let showEarlier: () -> Void = { [weak model] in model?.showEarlier() }
        let consumeJump: () -> Void = { [weak model] in model?.jumpRequest = nil }
        let restore = model.openPosition
        let unreadBelow = model.unreadBelow
        let savePosition: (TranscriptPosition) -> Void = { [weak model] in model?.savePosition($0) }
        let consumeRestore: () -> Void = { [weak model] in model?.openPosition = nil }
        let endSignal: (EndSignal) -> Void = { [weak model] in model?.endSignal($0) }
        return GeometryReader { proxy in
            // The collection runs under the bars and the keyboard; what they cover reaches it as insets.
            let safe = proxy.safeAreaInsets
            TranscriptCollection(
                input: TranscriptInput(
                    items: items, hasEarlier: hasEarlier, sendCount: sendCount, sendKind: sendKind, turnCount: turnCount,
                    replyStartID: replyStartID,
                    newestRequestRowID: newestRequestRowID, sideCardCount: sideCardCount, jump: jump,
                    insets: UIEdgeInsets(top: safe.top, left: 0, bottom: safe.bottom, right: 0), environment: environment,
                    restore: restore, unreadBelow: unreadBelow
                ),
                state: scroll, actions: actions, toggleTurn: toggleTurn, showEarlier: showEarlier, consumeJump: consumeJump,
                savePosition: savePosition, consumeRestore: consumeRestore, isStableID: ChatViewModel.isStablePositionID,
                endSignal: endSignal
            )
            .ignoresSafeArea()
        }
        .overlay {
            if rows.isEmpty, model.phase == .ready {
                EmptyChat(isBot: isBot, profile: model.target.profile, startsInDefaultProject: startsInDefaultProject)
            }
        }
    }

    /// A tap on any block of a reply shows or hides the actions under it.
    private var toggleTurn: (String) -> Void {
        { [weak model] id in withAnimation(.smooth(duration: 0.25)) { model?.toggleExpanded(id) } }
    }

    /// What the rows can do. The closures hold the model weakly: the controller keeps them for the life of the screen.
    private var actions: ChatRowActions {
        ChatRowActions(
            toggle: { [weak model] id in withAnimation(.smooth(duration: 0.25)) { model?.toggleExpanded(id) } },
            openAttachment: { [weak model] in model?.openFile(attachment: $0, source: $1) },
            retryMessage: { [weak model] in model?.retry(messageID: $0) },
            retryTurn: { [weak model] in model?.retryLastTurn() },
            editMessage: { [weak model] in model?.beginEdit(itemID: $0) },
            regenerate: { [weak model] in model?.requestRegenerate(fromItem: $0) },
            answerApproval: { [weak model] in model?.answer($0, choice: $1) },
            dismissSide: { [weak model] in model?.dismissSideTask(id: $0) },
            openAgent: { [weak model] in model?.controls.openedAgentID = $0.id },
            branchTurn: { [weak model] in model?.branchTurn($0) },
            turnText: { [weak model] in model?.turnText(endingAt: $0) ?? "" },
            showArtifacts: { [weak model] in model?.showArtifacts(turn: $0) },
            readAloud: model.voice.isAvailable ? { [weak model] in model?.toggleReadAloud(turnItem: $0) } : nil,
            readingAloudItemID: { [weak model] in model?.readingAloudItemID },
            retrySide: { [weak model] in model?.retrySideTask(id: $0) },
            answerClarify: { [weak model] in model?.answer($0, answers: $1) },
            answerConnection: { [weak model] in model?.answer($0, with: $1) },
            answerInput: { [weak model] in model?.answer($0, value: $1) },
            answerOther: { [weak model] in model?.answer($0, value: $1) },
            images: model.images,
            clarifyTitle: clarifyTitle,
            approvalTitle: "\(agentName ?? "Hermes") wants to run"
        )
    }

    /// "<Agent> has a question" for a chat of an agent that is not the default one and is known now (the roster, or what
    /// the last launch cached); today's title otherwise, so it never flips later.
    private var clarifyTitle: String {
        agentName.map { "\($0) has a question" } ?? ClarifyCard.defaultTitle
    }

    /// The chat's agent when it is not the default one and is known now; nil otherwise.
    private var agentName: String? {
        guard let scope = model.target.profile, let title = botsDirectory?.lookSnapshot(forProfile: scope)?.title, !title.isEmpty
        else { return nil }
        return title
    }

    /// A new chat without a chosen project runs in the agent's default one.
    private var startsInDefaultProject: Bool {
        if case let .newChat(_, _, workspace) = model.target { return workspace == nil }
        return false
    }

    private var isBot: Bool {
        if case .bot = model.target { return true }
        return false
    }

    private func retryNoticeID(in rows: [ChatRow]) -> String? {
        guard !model.isRunning, case let .notice(notice)? = rows.last, notice.kind == .error else { return nil }
        return rows.last?.id
    }
}

/// The transcript's collection view in SwiftUI (the chat's and the group chat's: a group chat has no `ChatRowActions`).
struct TranscriptCollection: UIViewControllerRepresentable {
    let input: TranscriptInput
    let state: TranscriptScrollState
    let actions: ChatRowActions?
    var identifier = "chat.transcript"
    let toggleTurn: (String) -> Void
    let showEarlier: () -> Void
    let consumeJump: () -> Void
    /// Where the reader is, when it is worth keeping (see `TranscriptViewController.savePosition`), whether an entry can be a
    /// reading position, and the first layout having taken the position it opened on. The closures hold the model weakly.
    var savePosition: (TranscriptPosition) -> Void = { _ in }
    var consumeRestore: () -> Void = {}
    var isStableID: (String) -> Bool = { _ in true }
    /// Whether the end of the transcript is in front of the reader (see `EndSignal`). The closure holds the model weakly.
    var endSignal: (EndSignal) -> Void = { _ in }

    @Environment(\.displayScale) private var displayScale

    func makeUIViewController(context: Context) -> TranscriptViewController {
        let controller = TranscriptViewController(state: state, actions: actions, pixel: 1 / max(1, displayScale))
        controller.loadViewIfNeeded()
        controller.collectionView.accessibilityIdentifier = identifier
        return controller
    }

    func updateUIViewController(_ controller: TranscriptViewController, context: Context) {
        controller.showEarlier = showEarlier
        controller.savePosition = savePosition
        controller.consumeRestore = consumeRestore
        controller.endSignal = endSignal
        controller.isStableID = isStableID
        controller.consumeJump = consumeJump
        controller.update(input, actions: actions, toggleTurn: toggleTurn)
    }
}
