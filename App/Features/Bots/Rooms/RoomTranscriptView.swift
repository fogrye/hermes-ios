import HermesCore
import SwiftUI

/// A group chat's transcript: the same bottom-anchored collection view as the chat's (`TranscriptViewController`), so a send
/// follows the end and stops at the first reply's top by the same rule (`ChatFollowRule`), with the same jump button. A view
/// of its own so that the screen's chrome (toolbar, composer) does not re-evaluate with every poll.
///
/// SwiftUI owns what is around the list (the loading and failure states, the jump button); the rows are `RoomCell`s.
struct RoomTranscriptView: View {
    let model: RoomViewModel

    @Environment(\.openURL) private var openURL
    /// What the collection reports back: the jump button's state. A reference type that drives only the button.
    @State private var scroll = TranscriptScrollState()

    var body: some View {
        let rows = model.rows
        transcript
            .overlay { placeholder(isEmpty: rows.isEmpty) }
            .overlay(alignment: .bottomTrailing) {
                if ChatFollowRule.showsJumpButton(hasContentBelow: scroll.hasContentBelow, isFollowing: scroll.isFollowing),
                   !rows.isEmpty {
                    ScrollToBottomButton(isStreaming: model.isBusy, hasNewCard: false) {
                        scroll.jumpToBottom()
                    }
                    .padding(.trailing, Theme.Spacing.l)
                    .padding(.bottom, Theme.Spacing.s)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
    }

    private var transcript: some View {
        let context = RoomCellContext(resolver: model.resolver, actions: actions)
        let items = model.transcriptItems(context: context)
        let environment = TranscriptEnvironment(
            openURL: openURL, showToast: ShowToastAction { [weak model] in model?.toast = $0 }, markdownMedia: nil,
            markdownFiles: nil, chatFiles: nil, canvasResolver: nil
        )
        let sendCount = model.sendCount
        let replyStartID = model.replyStartID
        let restore = model.openPosition
        let unreadBelow = model.unreadBelow
        let savePosition: (TranscriptPosition) -> Void = { [weak model] in model?.savePosition($0) }
        let consumeRestore: () -> Void = { [weak model] in model?.openPosition = nil }
        return GeometryReader { proxy in
            // The collection runs under the bars and the keyboard; what they cover reaches it as insets.
            let safe = proxy.safeAreaInsets
            TranscriptCollection(
                input: TranscriptInput(
                    items: items, hasEarlier: false, sendCount: sendCount, sendKind: .message, replyStartID: replyStartID,
                    newestRequestRowID: nil, sideCardCount: 0,
                    insets: UIEdgeInsets(top: safe.top, left: 0, bottom: safe.bottom, right: 0), environment: environment,
                    restore: restore, unreadBelow: unreadBelow
                ),
                state: scroll, actions: nil, identifier: "room.transcript", toggleTurn: { _ in }, showEarlier: {}, consumeJump: {},
                savePosition: savePosition, consumeRestore: consumeRestore, isStableID: RoomViewModel.isStablePositionID
            )
            .ignoresSafeArea()
        }
    }

    /// What a room that has no rows yet shows in place of them: the wait for the first answer, or why there is none.
    @ViewBuilder
    private func placeholder(isEmpty: Bool) -> some View {
        if isEmpty {
            switch model.loadState {
            case .loading:
                ProgressView()
            case let .failed(message):
                ContentUnavailableView {
                    Label("Couldn't open the group chat", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                }
            case .idle, .loaded:
                EmptyView()
            }
        }
    }

    /// What the cells can do. The closures hold the model weakly: the transcript keeps them for the life of the screen.
    private var actions: RoomCellActions {
        RoomCellActions(
            replyTo: { [weak model] id in
                if let member = model?.member(id: id) { model?.replyTo(member) }
            },
            replyInThread: { [weak model] id, excerpt in model?.replyInThread(id, excerpt: excerpt) },
            resend: { [weak model] id in Task { await model?.resend(id) } },
            discard: { [weak model] id in model?.discard(id) },
            answer: { [weak model] action, choice in Task { await model?.answer(action, choice: choice) } },
            retry: { [weak model] action in Task { await model?.retry(action) } },
            continueDiscussion: { [weak model] in Task { await model?.continueDiscussion() } }
        )
    }
}
