import HermesChat
import HermesCore
import SwiftUI

/// A conversation: streaming transcript pinned to the bottom, composer in the bottom safe-area inset.
struct ChatView: View {
    let model: ChatViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    /// True while the transcript follows its end (new content scrolls into view). Only the user's own scrolling
    /// turns it off; layout changes (streaming growth, the composer resizing, the keyboard) never do.
    @State private var isFollowing = true
    @State private var scrollPhase = ScrollPhase.idle
    /// Last scroll measurements. A reference type on purpose: writing to it must not re-render the view (a `@State`
    /// distance fed back into body and the re-pin made the transcript relayout endlessly).
    @State private var tracker = ScrollTracker()
    @State private var endRowID: String?
    @State private var viewing: MessageAttachment?
    @State private var selecting: SelectableText?
    @State private var toast: ToastMessage?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var isConfirmingDelete = false

    private static let statusID = "status-line"
    /// How many screens above the first visible row the next page of older rows is requested.
    private static let prefetchScreens: CGFloat = 3
    private static let prependCooldown = Duration.milliseconds(500)

    init(model: ChatViewModel) {
        self.model = model
    }

    var body: some View {
        let all = model.rows
        let start = model.windowStart(in: all)
        let rows = start > 0 ? Array(all[start...]) : all
        content(rows, hasEarlier: start > 0)
            .overlay(alignment: .bottomTrailing) {
                if !isFollowing, !rows.isEmpty {
                    ScrollToBottomButton(isStreaming: model.isRunning, action: jumpToBottom)
                        .padding(.trailing, Theme.Spacing.l)
                        .padding(.bottom, Theme.Spacing.s)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerView(model: model.composer, onSend: model.send, onStop: model.stop)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(.hidden, for: .tabBar)
            .navigationTitle(model.title)
            .toolbar { toolbar }
            .toast($toast)
            .sheet(item: $selecting) { SelectTextSheet(item: $0) }
            .task { await model.run() }
            .onChange(of: model.errorMessage) { _, message in
                guard let message else { return }
                toast = .error(message)
                model.errorMessage = nil
            }
            .background { DraftPersistence(composer: model.composer, save: model.saveDraft) }
            .onChange(of: model.sendCount) {
                isFollowing = true
                scrollToEnd()
            }
            .toolbarVisibility(viewing == nil ? .automatic : .hidden, for: .navigationBar)
            .statusBarHidden(viewing != nil)
            .overlay {
                // An overlay, not a cover: presenting a cover makes this screen disappear, which stops the live stream.
                if let attachment = viewing {
                    ImageViewer(attachment: attachment, images: model.images) { viewing = nil }
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: viewing == nil)
            .alert("Rename session", isPresented: $isRenaming) {
                TextField("Untitled session", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { Task { await model.rename(to: renameText) } }
            } message: {
                Text("Leave empty to clear.")
            }
            .confirmationDialog("Delete session?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task { if await model.delete() { dismiss() } }
                }
            } message: {
                Text("This permanently removes the conversation.")
            }
    }

    // MARK: Transcript

    @ViewBuilder
    private func content(_ rows: [ChatRow], hasEarlier: Bool) -> some View {
        // Skeleton → transcript (and failure → transcript) crossfade; only the transcript area changes, the navigation
        // bar and the composer stay put. A chat that opens from the cache never shows a skeleton.
        Group {
            switch model.phase {
            case .failed(let message) where rows.isEmpty:
                ContentUnavailableView {
                    Label("Couldn't open chat", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await model.reload() } }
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
        case .failed where rows.isEmpty: 1
        case .loading where rows.isEmpty: 0
        default: 2
        }
    }

    private func transcript(_ rows: [ChatRow], hasEarlier: Bool) -> some View {
        let retryID = retryNoticeID(in: rows)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                ForEach(rows) { row in
                    ChatRowView(
                        row: row, expansion: model.expansion(of: row),
                        isAnswering: Self.isAnswering(row, in: model.answeringRequestIDs),
                        offersRetry: row.id == retryID, animatesIn: model.freshRowIDs.contains(row.id),
                        actions: actions
                    )
                    .equatable()
                }
                if model.showsStatusLine {
                    StatusLine(text: model.statusLabel, startedAt: model.transcript.turnStartedAt)
                        .fadesIn()
                        .id(Self.statusID)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
        }
        .contentMargins(.bottom, Theme.Spacing.l, for: .scrollContent)
        // Start at the end, and keep short transcripts at the bottom. Size changes are handled explicitly below.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .scrollPosition($scrollPosition)
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { _, newPhase in
            if newPhase == .interacting { tracker.hasScrolled = true }
            scrollPhase = newPhase
            if newPhase == .idle { loadEarlierIfNeeded(hasEarlier: hasEarlier) }
            // A programmatic scroll that ended short of a still-growing end is finished off once the view is at rest.
            if ChatFollowRule.shouldRepin(phase: newPhase, isFollowing: isFollowing, distance: tracker.distance) { scrollToEnd() }
        }
        // Every change of the scrollable extent (a taller or shorter row, a composer that grew or shrank, the keyboard)
        // and every scroll lands here: the user's own scrolling decides whether the end is followed, and while following
        // at rest the view re-pins to the end without animation.
        .onScrollGeometryChange(for: ScrollExtent.self) { ScrollExtent($0) } action: { _, extent in
            tracker.offset = extent.offset
            tracker.isNearTop = extent.offset < extent.size.containerHeight * Self.prefetchScreens
            compensatePrepend(extent, hasEarlier: hasEarlier)
            tracker.distance = extent.distance
            let following = ChatFollowRule.isFollowing(phase: scrollPhase, distance: extent.distance, current: isFollowing)
            if following != isFollowing { withAnimation(.snappy(duration: 0.2)) { isFollowing = following } }
            // Re-pin when the scrollable size changed, never merely because the distance is not zero: pinning itself
            // changes the distance, and acting on that would loop.
            let resized = tracker.size != extent.size
            tracker.size = extent.size
            if resized, ChatFollowRule.shouldRepin(phase: scrollPhase, isFollowing: following, distance: extent.distance) {
                scrollToEnd()
            }
        }
        .onChange(of: rows.last?.id, initial: true) { _, id in endRowID = id }
        .overlay {
            if rows.isEmpty, model.phase == .ready { EmptyChat(isBot: isBot) }
        }
        .accessibilityIdentifier("chat.transcript")
    }

    private var actions: ChatRowActions {
        ChatRowActions(
            toggle: { id in withAnimation(.smooth(duration: 0.25)) { model.toggleExpanded(id) } },
            openImage: { viewing = $0 },
            retryMessage: { model.retry(messageID: $0) },
            retryTurn: { model.retryLastTurn() },
            answerApproval: { model.answer($0, choice: $1) },
            answerClarify: { model.answer($0, answers: $1) },
            selectText: { selecting = $0 },
            images: model.images
        )
    }

    private var isBot: Bool {
        if case .bot = model.target { return true }
        return false
    }

    private func retryNoticeID(in rows: [ChatRow]) -> String? {
        guard !model.isRunning, case let .notice(notice)? = rows.last, notice.kind == .error else { return nil }
        return rows.last?.id
    }

    private static func isAnswering(_ row: ChatRow, in ids: Set<String>) -> Bool {
        guard !ids.isEmpty, case let .request(request) = row else { return false }
        return ids.contains(request.id)
    }

    private func jumpToBottom() {
        isFollowing = true
        withAnimation(.smooth) { scrollToEnd() }
    }

    /// Prepends the next page of older rows while the reader is still screens away from the top, and keeps what they
    /// look at exactly in place. Only at rest: the content grows above the viewport, and putting the offset right while a
    /// fling is in progress would stop its momentum. The offset is corrected in `onScrollGeometryChange` as soon as the
    /// taller content arrives (no animation), by the height the prepended rows added.
    private func loadEarlierIfNeeded(hasEarlier: Bool) {
        guard hasEarlier, tracker.isNearTop, tracker.hasScrolled, scrollPhase == .idle, tracker.prependBaseline == nil,
              .now >= tracker.cooldownUntil, let height = tracker.size?.contentHeight
        else { return }
        isFollowing = false
        tracker.prependBaseline = height
        tracker.prependedAt = .now
        model.showEarlier()
    }

    /// Called with every geometry change: puts the offset right after a prepend, once the content has grown.
    private func compensatePrepend(_ extent: ScrollExtent, hasEarlier: Bool) {
        guard let baseline = tracker.prependBaseline else { return }
        if .now - tracker.prependedAt > .seconds(2) {
            tracker.prependBaseline = nil // the page never changed the height; do not mistake later growth for it
            return
        }
        guard extent.size.contentHeight != baseline else { return }
        tracker.prependBaseline = nil
        scrollPosition.scrollTo(y: extent.offset + (extent.size.contentHeight - baseline))
        // The next page (if the reader is still near the top) waits for the corrected layout to settle.
        tracker.cooldownUntil = .now + Self.prependCooldown
        Task { @MainActor in
            try? await Task.sleep(for: Self.prependCooldown + .milliseconds(50))
            loadEarlierIfNeeded(hasEarlier: hasEarlier)
        }
    }

    /// The last thing in the transcript: pinning aligns its bottom with the visible bottom. (`scrollTo(edge: .bottom)` alone
    /// leaves the view short once content grew below a position that already is "at the bottom edge", so the end is
    /// targeted by identity.)
    private var endTargetID: String? {
        model.showsStatusLine ? Self.statusID : endRowID
    }

    private func scrollToEnd() {
        if let id = endTargetID {
            scrollPosition.scrollTo(id: id, anchor: .bottom)
        } else {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    /// Points between the visible bottom edge and the end of the content (0 at the end, negative when overscrolled).
    /// The visible bottom is the container's, minus the bottom inset the composer occupies.
    nonisolated static func distanceFromBottom(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(model.title)
                    .font(.headline)
                    .lineLimit(1)
                    .contentTransition(.interpolate)
                // The subtitle line is always laid out (a blank one while the model is unknown): the title never
                // moves when the model name arrives.
                Text(model.modelSubtitle ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .animation(.smooth(duration: 0.3), value: model.title)
            .animation(.smooth(duration: 0.3), value: model.modelSubtitle)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("chat.title")
        }
        if model.canManageSession {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") {
                        renameText = model.title == "Untitled session" ? "" : model.title
                        isRenaming = true
                    }
                    Button(model.isPinned ? "Unpin" : "Pin", systemImage: model.isPinned ? "pin.slash" : "pin") {
                        Task { await model.togglePinned() }
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Chat options")
                .accessibilityIdentifier("chat.menu")
            }
        }
    }
}

/// Content height, bottom inset (composer) and container height (keyboard): what makes the end move.
private struct ScrollSize: Equatable {
    var contentHeight: CGFloat
    var bottomInset: CGFloat
    var containerHeight: CGFloat
}

/// The scroll size plus how far the view sits above the end, in half-point steps so ordinary scrolling does not flood
/// the handler.
private struct ScrollExtent: Equatable {
    var size: ScrollSize
    var distance: CGFloat
    var offset: CGFloat

    init(_ geometry: ScrollGeometry) {
        size = ScrollSize(
            contentHeight: geometry.contentSize.height, bottomInset: geometry.contentInsets.bottom,
            containerHeight: geometry.containerSize.height
        )
        distance = (ChatView.distanceFromBottom(geometry) * 2).rounded() / 2
        offset = (geometry.contentOffset.y * 3).rounded() / 3
    }
}

/// Mutable scroll measurements that do not drive rendering.
private final class ScrollTracker {
    var distance: CGFloat = 0
    var size: ScrollSize?
    var offset: CGFloat = 0
    /// The reader is within the prefetch distance of the first rendered row.
    var isNearTop = false
    /// The user has touched the transcript at least once (nothing pages in on open or from layout changes alone).
    var hasScrolled = false
    /// Content height when older rows were prepended; the next height change is the prepended rows arriving.
    var prependBaseline: CGFloat?
    var prependedAt = ContinuousClock.Instant.now
    /// No further page is requested before this instant, so the corrected layout settles first.
    var cooldownUntil = ContinuousClock.Instant.now
}

/// Saves the draft whenever it changes. A leaf of its own so that reading `draft` (every keystroke) re-evaluates only
/// this empty view, not the whole chat screen.
private struct DraftPersistence: View {
    let composer: ComposerViewModel
    let save: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: composer.draft) { save() }
    }
}
