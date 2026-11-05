import HermesChat
import HermesCore
import SwiftUI

/// A conversation: streaming transcript pinned to the bottom, composer in the bottom safe-area inset.
struct ChatView: View {
    let model: ChatViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.connectionStatus) private var connectionStatus
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    /// True while the transcript follows its end (new content scrolls into view). Starts true so that opening a chat
    /// lands at the end and stays there while the layout settles; after that only the jump button starts it and only
    /// the user's own scrolling or a send stops it. Layout changes (streaming growth, the composer resizing, the
    /// keyboard) never change it.
    @State private var isFollowing = true
    /// The follow state is still the one of opening the chat (ends by itself once the layout has settled).
    @State private var followsFromOpen = true
    /// Real content extends below the viewport (the jump button shows).
    @State private var hasContentBelow = false
    /// `model.sendCount` when this screen opened: the sends since then are the turns grouped (and anchored) below.
    @State private var sendsAtOpen: Int
    /// Height the last turn reserves (see `TurnFill`): the scroll frame less the end margin, measured from the scroll
    /// geometry (it only changes with the nav bar or the orientation, not with the composer or the keyboard).
    @State private var reservedHeight: CGFloat = 0
    @State private var scrollPhase = ScrollPhase.idle
    /// Last scroll measurements. A reference type on purpose: writing to it must not re-render the view (a `@State`
    /// distance fed back into body and the re-pin made the transcript relayout endlessly).
    @State private var tracker = ScrollTracker()
    @State private var viewing: MessageAttachment?
    @State private var selecting: SelectableText?
    @State private var toast: ToastMessage?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var isConfirmingDelete = false

    nonisolated fileprivate static let contentSpace = "chat.transcript.content"
    /// How many screens above the first visible row the next page of older rows is requested.
    private static let prefetchScreens: CGFloat = 3
    private static let prependCooldown = Duration.milliseconds(500)
    /// Space kept between the end of the content and the composer.
    private static let endMargin = Theme.Spacing.l
    /// Space between the navigation bar and the user message a send anchors at the top.
    private static let anchorGap = Theme.Spacing.s
    /// How long opening a chat keeps the end pinned while the lazily measured rows settle.
    private static let openSettle = Duration.seconds(1.5)

    init(model: ChatViewModel) {
        self.model = model
        _sendsAtOpen = State(initialValue: model.sendCount)
    }

    var body: some View {
        let all = model.rows
        let start = model.windowStart(in: all)
        let rows = start > 0 ? Array(all[start...]) : all
        content(rows, hasEarlier: start > 0)
            .overlay(alignment: .bottomTrailing) {
                if ChatFollowRule.showsJumpButton(hasContentBelow: hasContentBelow, isFollowing: isFollowing), !rows.isEmpty {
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
            .onChange(of: model.sendCount) { anchorSentMessage() }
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
        // The turns sent since this screen opened are grouped (see `TranscriptTurns`); everything older is flat.
        let groupStart = TranscriptTurns.groupStart(in: rows, sends: model.sendCount - sendsAtOpen)
        let head = groupStart.map { rows[..<$0] } ?? rows[...]
        let turns = groupStart.map { TranscriptTurns.turns(in: rows, from: $0) } ?? []
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                ForEach(head) { rowView($0, retryID: retryID) }
                ForEach(turns) { turn in
                    let isLast = turn.id == turns.last?.id
                    TurnFill(minHeight: isLast ? reservedHeight : 0, topGap: isLast ? Self.anchorGap : 0, onFrame: isLast ? { frame in
                        tracker.turnID = turn.id
                        tracker.turnTop = frame.x
                        tracker.realEnd = frame.y
                        if tracker.pendingAnchor == turn.id { beginAnchoring() }
                        refreshBelow()
                    } : nil) {
                        ForEach(turn.rows) { rowView($0, retryID: retryID) }
                        if isLast { statusLine }
                    }
                }
                if turns.isEmpty { statusLine }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
            .coordinateSpace(.named(Self.contentSpace))
        }
        .contentMargins(.bottom, Self.endMargin, for: .scrollContent)
        // Start at the end, and keep short transcripts at the bottom. Size changes are handled explicitly below.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .scrollPosition($scrollPosition)
        .scrollDismissesKeyboard(.interactively)
        // The scroll frame (what a turn reserves, see `TurnFill`) and the navigation bar's height, measured from the
        // layout itself so that the values the keyboard passes through while it animates are never taken as final.
        .onGeometryChange(for: CGSize.self) {
            CGSize(width: $0.safeAreaInsets.top, height: $0.size.height + $0.safeAreaInsets.bottom)
        } action: { measured in
            tracker.topInset = measured.width
            let reserved = measured.height - Self.endMargin
            if abs(reserved - reservedHeight) >= 1 { reservedHeight = reserved }
        }
        .onScrollPhaseChange { _, newPhase in
            if newPhase == .interacting {
                tracker.hasScrolled = true
                tracker.anchoring = nil
            }
            scrollPhase = newPhase
            if newPhase == .idle { loadEarlierIfNeeded(hasEarlier: hasEarlier) }
            // A programmatic scroll that ended short of a still-growing end is finished off once the view is at rest.
            if ChatFollowRule.shouldRepin(phase: newPhase, isFollowing: isFollowing, distance: tracker.distance) { scrollToEnd() }
        }
        // Every change of the scrollable extent (a taller or shorter row, a composer that grew or shrank, the keyboard)
        // and every scroll lands here: the user's own scrolling decides whether the end is followed, and while following
        // at rest the view re-pins to the end without animation. Not following, nothing here moves the view.
        .onScrollGeometryChange(for: ScrollExtent.self) { ScrollExtent($0) } action: { _, extent in
            tracker.offset = extent.offset
            tracker.isNearTop = extent.offset < extent.size.containerHeight * Self.prefetchScreens
            compensatePrepend(extent, hasEarlier: hasEarlier)
            tracker.extent = extent
            let below = refreshBelow()
            apply(.scrolled(phase: scrollPhase, distance: below))
            // Re-pin when the scrollable size changed, never merely because the distance is not zero: pinning itself
            // changes the distance, and acting on that would loop.
            let resized = tracker.size != extent.size
            tracker.size = extent.size
            if resized, ChatFollowRule.shouldRepin(phase: scrollPhase, isFollowing: isFollowing, distance: below) {
                scrollToEnd()
            }
        }
        .task {
            try? await Task.sleep(for: Self.openSettle)
            if followsFromOpen { apply(.openSettled) }
        }
        .overlay {
            if rows.isEmpty, model.phase == .ready { EmptyChat(isBot: isBot) }
        }
        .accessibilityIdentifier("chat.transcript")
    }

    private func rowView(_ row: ChatRow, retryID: String?) -> some View {
        ChatRowView(
            row: row, expansion: model.expansion(of: row),
            isAnswering: Self.isAnswering(row, in: model.answeringRequestIDs),
            offersRetry: row.id == retryID, animatesIn: model.freshRowIDs.contains(row.id),
            actions: actions
        )
        .equatable()
    }

    @ViewBuilder
    private var statusLine: some View {
        if model.showsStatusLine {
            StatusLine(text: model.statusLabel, startedAt: model.transcript.turnStartedAt)
                .fadesIn()
        }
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

    /// The jump button: scroll to the latest content and follow it until the user scrolls away.
    private func jumpToBottom() {
        followsFromOpen = false
        apply(.jumpTapped)
        withAnimation(.smooth) { scrollToEnd() }
    }

    private func apply(_ event: ChatFollowRule.Event) {
        let next = ChatFollowRule.following(isFollowing, after: event)
        guard next != isFollowing else { return }
        followsFromOpen = false
        withAnimation(.snappy(duration: 0.2)) { isFollowing = next }
    }

    /// A send: the new user message goes to the top of the viewport (the turn it starts is at least a viewport tall,
    /// see `TurnFill`), and the reply streams below it without moving the view.
    private func anchorSentMessage() {
        followsFromOpen = false
        apply(.sent)
        guard let id = TranscriptTurns.anchorID(in: model.rows) else { return }
        let turnID = TranscriptTurns.turnID(for: id)
        tracker.pendingAnchor = turnID
        // The new turn may have been laid out (and reported) before this runs.
        if tracker.turnID == turnID { beginAnchoring() }
    }

    /// Landing a send takes two steps, because rows far from the viewport only have estimated heights, and a position
    /// computed from estimates lands anywhere: first go to the real end (the new turn is right there, so it is laid
    /// out and measured for real), then scroll that measured turn to the top. Each step is repeated at rest until it
    /// holds. The user's own scrolling ends it.
    private func beginAnchoring() {
        tracker.pendingAnchor = nil
        tracker.anchoring = tracker.turnID
        tracker.anchorLanding = false
        tracker.anchorRetries = 0
        Task { @MainActor in
            for _ in 0..<60 {
                guard tracker.anchoring != nil else { return }
                if scrollPhase == .idle { anchorStep() }
                try? await Task.sleep(for: .milliseconds(120))
            }
            tracker.anchoring = nil
        }
    }

    private var anchorOffset: CGFloat { tracker.turnTop - Self.anchorGap - tracker.topInset }

    /// `ScrollPosition.scrollTo(y:)` counts from the top of the content, `ScrollGeometry.contentOffset` from the top of
    /// the visible area (the navigation bar's height above it): this scrolls to a content offset as reported.
    private func scrollTo(offset: CGFloat) {
        scrollPosition.scrollTo(y: offset + tracker.topInset)
    }

    private func anchorStep() {
        guard let turn = tracker.anchoring else { return }
        guard turn == tracker.turnID, tracker.anchorRetries < 12 else {
            tracker.anchoring = nil
            return
        }
        if !tracker.anchorLanding {
            guard tracker.distance > 1 else {
                tracker.anchorLanding = true
                tracker.anchorRetries = 0
                withAnimation(.smooth(duration: 0.4)) { scrollTo(offset: anchorOffset) }
                return
            }
            tracker.anchorRetries += 1
            scrollToEnd()
        } else if abs(anchorOffset - tracker.offset) <= 1 {
            tracker.anchoring = nil
        } else {
            tracker.anchorRetries += 1
            scrollTo(offset: anchorOffset)
        }
    }

    /// How far (pt) real content extends below the visible bottom edge: the scroll distance to the end less the blank
    /// space the last turn keeps below its reply. Also updates whether the jump button is offered.
    @discardableResult
    private func refreshBelow() -> CGFloat {
        guard let extent = tracker.extent else { return tracker.distance }
        var below = extent.distance
        if let end = tracker.realEnd { below -= max(0, extent.size.contentHeight - end) }
        tracker.distance = below
        let extends = ChatFollowRule.extendsBelow(distance: below)
        if extends != hasContentBelow { withAnimation(.snappy(duration: 0.2)) { hasContentBelow = extends } }
        return below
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
        scrollTo(offset: extent.offset + (extent.size.contentHeight - baseline))
        // The next page (if the reader is still near the top) waits for the corrected layout to settle.
        tracker.cooldownUntil = .now + Self.prependCooldown
        Task { @MainActor in
            try? await Task.sleep(for: Self.prependCooldown + .milliseconds(50))
            loadEarlierIfNeeded(hasEarlier: hasEarlier)
        }
    }

    /// Scrolls to the end of the real content (not the blank space under a short reply) by offset: the scroll position
    /// plus how far the content still extends below it. Not by the identity of the last row: a row taller than the
    /// viewport lands on its top, not its bottom.
    private func scrollToEnd() {
        guard let extent = tracker.extent else {
            scrollPosition.scrollTo(edge: .bottom)
            return
        }
        guard tracker.distance > 0 else { return }
        scrollTo(offset: extent.offset + tracker.distance)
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
                Text(connectionStatus?.display?.text ?? model.modelSubtitle ?? " ")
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
    /// How far (pt) real content extends below the visible bottom edge.
    var distance: CGFloat = 0
    var size: ScrollSize?
    var extent: ScrollExtent?
    var offset: CGFloat = 0
    /// Bottom of the real content (before the blank space of the last turn), in content coordinates.
    var realEnd: CGFloat?
    /// The turn a send is landing at the top (refined while at rest) and how often it was moved again.
    var anchoring: String?
    /// False while going to the end first, true once the turn itself is being landed.
    var anchorLanding = false
    var anchorRetries = 0
    /// The last turn's id and where its first row starts, in content coordinates.
    var turnID: String?
    var turnTop: CGFloat = 0
    /// A send waits for this turn to be laid out before scrolling to it.
    var pendingAnchor: String?
    /// The navigation bar's height: the content offset at which content y = 0 sits just below it is `-topInset`.
    var topInset: CGFloat = 0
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

/// One turn of the transcript. The last one reserves a minimum height of the whole scroll frame (what the composer
/// and keyboard may cover included), so that a send can scroll its user message to the top of the viewport while the
/// reply is still short, whatever the keyboard does afterwards: the blank space below a short reply is the turn's
/// minimum height minus the reply, so it shrinks in the very layout pass the reply grows in (no measured spacer
/// trailing behind), and the content never gets shorter than the reading position needs. It reports where the real
/// content of the turn ends.
private struct TurnFill<Content: View>: View {
    let minHeight: CGFloat
    let topGap: CGFloat
    /// Called with where the turn's real content starts and ends (`x`, `y`), in content coordinates.
    let onFrame: ((CGPoint) -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGPoint.self) {
                let frame = $0.frame(in: .named(ChatView.contentSpace))
                return CGPoint(x: (frame.minY * 2).rounded() / 2, y: (frame.maxY * 2).rounded() / 2)
            } action: { onFrame?($0) }
            .frame(minHeight: minHeight, alignment: .top)
            .padding(.top, topGap)
    }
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
