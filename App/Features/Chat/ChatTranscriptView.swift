import HermesChat
import HermesCore
import SwiftUI

/// The scrolling transcript: rows, following the end, landing a sent message at the top, paging in older rows. A view of
/// its own so that the screen's chrome (toolbar, composer, alerts) does not re-evaluate with every streamed batch.
struct ChatTranscriptView: View {
    nonisolated static let contentSpace = "chat.transcript.content"
    /// How many screens above the first visible row the next page of older rows is requested.
    private static let prefetchScreens: CGFloat = 3
    private static let prependCooldown = Duration.milliseconds(500)
    /// Space kept between the end of the content and the composer.
    private static let endMargin = Theme.Spacing.l
    /// Space between the navigation bar and the user message a send lands at the top.
    private static let anchorGap = Theme.Spacing.s
    /// How often opening a chat checks that the end is reached (and scrolls on when a scroll was dropped).
    private static let openTick = Duration.milliseconds(150)

    let model: ChatViewModel

    @Environment(\.displayScale) private var displayScale
    @State private var scrollPosition = ScrollPosition()
    /// True while the transcript follows its end (new content scrolls into view). Starts true so that opening a chat
    /// lands at the end and stays there while the layout settles; a send and the jump button start it too. Only the
    /// user's own scrolling, the sent message reaching the top, or the end of the opening grace period stop it. Layout
    /// changes (streaming growth, the composer resizing, the keyboard) never change it.
    @State private var isFollowing = true
    /// The follow state is still the one of opening the chat (ends by itself once the layout has settled).
    @State private var followsFromOpen = true
    /// Content extends below the viewport (the jump button shows).
    @State private var hasContentBelow = false
    /// A side answer arrived while the end was out of sight: the jump button carries a badge until the reader gets there.
    @State private var hasNewCard = false
    /// The user message a send is landing at the top: following the end stops once it gets there. `nil` otherwise.
    @State private var anchorRowID: String?
    @State private var scrollPhase = ScrollPhase.idle
    /// Last scroll measurements. A reference type on purpose: writing to it must not re-render the view (a `@State`
    /// distance fed back into body and the re-pin made the transcript relayout endlessly).
    @State private var tracker = ScrollTracker()

    var body: some View {
        let rows = model.rows
        content(rows, hasEarlier: model.hasEarlierRows)
            .overlay(alignment: .bottomTrailing) {
                if ChatFollowRule.showsJumpButton(hasContentBelow: hasContentBelow, isFollowing: isFollowing), !rows.isEmpty {
                    ScrollToBottomButton(isStreaming: model.isRunning, hasNewCard: hasNewCard, action: jumpToBottom)
                        .padding(.trailing, Theme.Spacing.l)
                        .padding(.bottom, Theme.Spacing.s)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .onChange(of: model.sendCount) { landSentMessage() }
            .onChange(of: model.newestRequestRowID) { _, id in revealRequest(id) }
            .onChange(of: model.sideCardCount) { old, new in if new > old { noteSideCard() } }
            .onChange(of: model.jumpRequest) { _, jump in if let jump { reveal(jump) } }
            .onDisappear { tracker.cancelTasks() }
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
        case .failed where rows.isEmpty: 1
        case .loading where rows.isEmpty: 0
        default: 2
        }
    }

    private func transcript(_ rows: [ChatRow], hasEarlier: Bool) -> some View {
        let retryID = retryNoticeID(in: rows)
        let entries = model.entries
        return ScrollView {
            // No spacing of the stack's own: every entry carries the space above it (`TranscriptEntry.gap`), so that the blocks
            // of one reply sit closer together than separate rows.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entries) { entryView($0, retryID: retryID) }
                statusLine(hasRows: !entries.isEmpty)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
            .coordinateSpace(.named(Self.contentSpace))
        }
        .contentMargins(.bottom, Self.endMargin, for: .scrollContent)
        // Short transcripts sit at the bottom, and the first layout starts at the end: without the initial-offset anchor
        // the lazy stack lays out (and measures) the top rows first and only then jumps to the end, doubling the work of
        // opening a long chat. Staying at the end while following is not the anchor's job (a sticky anchor carried a send
        // past the message at the top): that is the rule's (`ChatFollowRule`), through explicit offsets.
        .defaultScrollAnchor(.bottom, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($scrollPosition)
        .scrollDismissesKeyboard(.interactively)
        // The navigation bar's height, measured from the layout itself.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { top in
            tracker.topInset = ScrollExtent.snap(top, displayScale)
        }
        .onScrollPhaseChange { _, newPhase in
            if newPhase == .interacting { tracker.hasScrolled = true }
            // The user's own drag or fling: nothing follows or lands from here on, wherever the view is.
            if ChatFollowRule.isUserScrolling(newPhase) {
                anchorRowID = nil
                tracker.userMoved = true
                apply(.userScrolled)
            }
            scrollPhase = newPhase
            if newPhase == .idle { loadEarlierIfNeeded(hasEarlier: hasEarlier) }
            // A programmatic scroll that ended short of a still-growing end is finished off once the view is at rest.
            repinIfFollowing()
        }
        // Every change of the scrollable extent (a taller or shorter row, a composer that grew or shrank, the keyboard)
        // lands here: while following at rest the view re-pins to the end without animation. Not following, nothing here
        // moves the view.
        .onSettledScrollGeometry(scale: displayScale) { extent in
            tracker.offset = extent.offset
            tracker.isNearTop = extent.offset < extent.size.containerHeight * Self.prefetchScreens
            compensatePrepend(extent)
            landIfReached(extent)
            tracker.extent = extent
            refreshBelow()
            // Re-pin when the scrollable size changed, never merely because the distance is not zero: pinning itself
            // changes the distance, and acting on that would loop.
            let resized = tracker.size != extent.size
            tracker.size = extent.size
            if resized { repinIfFollowing() }
        }
        .task { await settleOpening() }
        .overlay {
            if rows.isEmpty, model.phase == .ready { EmptyChat(isBot: isBot) }
        }
        .accessibilityIdentifier("chat.transcript")
    }

    @ViewBuilder
    private func entryView(_ entry: TranscriptEntry, retryID: String?) -> some View {
        switch entry.content {
        case let .row(row):
            ChatRowView(
                row: row, expansion: model.presentation.expansion(of: row),
                isAnswering: Self.isAnswering(row, in: model.answeringRequestIDs),
                offersRetry: row.id == retryID, animatesIn: model.presentation.freshIDs.contains(row.id),
                isLanding: row.id == anchorRowID, canRewind: model.canRewind,
                actions: actions
            )
            .equatable()
            .padding(.top, entry.gap)
        case let .block(messageID, _, block, isStreaming, isLast):
            // A tap on any block of a reply shows or hides the actions under it. The reply fades in with its first block;
            // the blocks that follow while it streams just grow it, as text growing in one row did.
            AssistantBlockRow(block: block, messageID: messageID, isStreaming: isStreaming, isLast: isLast)
                .equatable()
                .contentShape(.rect)
                .onTapGesture { toggleExpanded("turn-\(messageID)") }
                .fadesIn(active: entry.isReplyStart && model.presentation.freshIDs.contains(messageID))
                .padding(.top, entry.gap)
        }
    }

    private func toggleExpanded(_ id: String) {
        withAnimation(.smooth(duration: 0.25)) { model.toggleExpanded(id) }
    }

    @ViewBuilder
    private func statusLine(hasRows: Bool) -> some View {
        if model.showsStatusLine {
            StatusLine(text: model.statusLabel, startedAt: model.transcript.turnStartedAt)
                .fadesIn()
                .padding(.top, hasRows ? TranscriptEntry.rowGap : 0)
        }
    }

    private var actions: ChatRowActions {
        ChatRowActions(
            toggle: { id in withAnimation(.smooth(duration: 0.25)) { model.toggleExpanded(id) } },
            openAttachment: { model.openFile(attachment: $0, source: $1) },
            retryMessage: { model.retry(messageID: $0) },
            retryTurn: { model.retryLastTurn() },
            editMessage: { model.beginEdit(itemID: $0) },
            regenerate: { model.requestRegenerate(fromItem: $0) },
            answerApproval: { model.answer($0, choice: $1) },
            dismissSide: { model.dismissSideTask(id: $0) },
            branchTurn: { model.branchTurn($0) },
            showArtifacts: { model.showArtifacts(turn: $0) },
            retrySide: { model.retrySideTask(id: $0) },
            answerClarify: { model.answer($0, answers: $1) },
            landingTopChanged: { [tracker] in tracker.anchorTop = $0 },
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

    // MARK: Following

    /// Opening a chat follows the end until the lazily measured rows have settled and the end is really reached (see
    /// `ChatFollowRule.openSettled`): a scroll to the end of a stale height estimate can be dropped, and nothing else
    /// would move the view again once the height stops changing, so every tick scrolls on from where the view is.
    private func settleOpening() async {
        let start = ContinuousClock.now
        while followsFromOpen {
            try? await Task.sleep(for: Self.openTick)
            guard followsFromOpen, !Task.isCancelled else { return }
            if ChatFollowRule.openSettled(elapsed: .now - start, distance: tracker.extent?.distance) {
                apply(.openSettled)
                return
            }
            repinIfFollowing()
        }
    }

    /// The jump button: scroll to the latest content and follow it until the user scrolls away.
    private func jumpToBottom() {
        followsFromOpen = false
        anchorRowID = nil
        apply(.jumpTapped)
        withAnimation(.smooth) { scrollToEnd() }
    }

    private func apply(_ event: ChatFollowRule.Event) {
        let next = ChatFollowRule.following(isFollowing, after: event)
        guard next != isFollowing else { return }
        followsFromOpen = false
        withAnimation(.snappy(duration: 0.2)) {
            isFollowing = next
            if next { hasNewCard = false }
        }
    }

    /// A side answer (`/btw`, `/background`) arrived. While the transcript follows its end the card is in view; otherwise it sits
    /// below what the reader sees (the card goes under the newest row), and the jump button says so until the end is reached.
    private func noteSideCard() {
        guard !isFollowing, !hasNewCard else { return }
        withAnimation(.snappy(duration: 0.2)) { hasNewCard = true }
    }

    /// "Show in Chat" (the artifacts sheet): the transcript stops following and scrolls to the entry, as the reader's own
    /// scrolling would; the jump button brings the end back.
    private func reveal(_ jump: TranscriptJump) {
        model.jumpRequest = nil
        followsFromOpen = false
        anchorRowID = nil
        tracker.userMoved = true
        apply(.userScrolled)
        withAnimation(.smooth) { scrollPosition.scrollTo(id: jump.entryID, anchor: .top) }
    }

    // MARK: Landing a send

    /// A send follows the end (the new message and the status line appear right above the composer, the reply fills in
    /// below them) until the message has risen to the top of the viewport; from there the reply streams below it and the
    /// view stays put. Nothing is reserved below the reply: a chat shorter than the screen just fills up.
    private func landSentMessage() {
        followsFromOpen = false
        tracker.anchorTop = nil
        tracker.userMoved = false
        anchorRowID = model.rows.newestUserRowID
        apply(.sent)
    }

    /// Content offset at which the landing message sits at the top, below the navigation bar.
    private var landingOffset: CGFloat? {
        guard anchorRowID != nil, let top = tracker.anchorTop else { return nil }
        return ChatFollowRule.landingOffset(messageTop: top, gap: Self.anchorGap, topInset: tracker.topInset)
    }

    // MARK: Geometry

    /// `ScrollPosition.scrollTo(y:)` counts from the top of the content, `ScrollGeometry.contentOffset` from the top of
    /// the visible area (the navigation bar's height above it): this scrolls to a content offset as reported.
    private func scrollTo(offset: CGFloat) {
        scrollPosition.scrollTo(y: offset + tracker.topInset)
    }

    /// Scrolls to the end of the content by offset (see `ChatFollowRule.endTarget`), not by the identity of the last row:
    /// a row taller than the viewport lands on its top, not its bottom. While a sent message is landing, the end is only
    /// followed as far as that message at the top.
    private func scrollToEnd() {
        guard let extent = tracker.extent,
              let target = ChatFollowRule.endTarget(
                  offset: extent.offset, distance: extent.distance, landingOffset: landingOffset
              )
        else { return }
        scrollTo(offset: target)
    }

    /// A request that arrives while nothing follows the end (a reply streaming below a sent message that has landed) would
    /// sit under the composer and the keyboard, and the turn waits for the answer. The view is scrolled to the end once
    /// (the card is the newest row), unless the reader has moved the transcript since the send: then the jump button (with
    /// its orange dot) stays the way to it. The follow state is not touched.
    private func revealRequest(_ id: String?) {
        guard id != nil, !isFollowing, !tracker.userMoved else { return }
        Task { @MainActor in
            // Twice: the card's own height is only known once its row has been laid out.
            for delay in [150, 500] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !isFollowing, !tracker.userMoved else { return }
                withAnimation(.smooth) { scrollToEnd() }
            }
        }
    }

    /// Puts the view back at the end while following, at rest, and short of it (see `ChatFollowRule.repinTarget`).
    private func repinIfFollowing() {
        guard let extent = tracker.extent,
              let target = ChatFollowRule.repinTarget(
                  isFollowing: isFollowing, phase: scrollPhase, offset: extent.offset, distance: extent.distance,
                  landingOffset: landingOffset
              )
        else { return }
        scrollTo(offset: target)
    }

    /// The sent message sits at the top: stop following, the reply streams below it without moving the view. Rows far
    /// from the viewport only have estimated heights, so the message only counts as landed once the content really
    /// reaches that far (`ChatFollowRule.hasLanded`).
    private func landIfReached(_ extent: ScrollExtent) {
        guard let limit = landingOffset,
              ChatFollowRule.hasLanded(offset: extent.offset, distance: extent.distance, landingOffset: limit)
        else { return }
        if let hold = ChatFollowRule.landingHold(offset: extent.offset, landingOffset: limit) { scrollTo(offset: hold) }
        anchorRowID = nil
        apply(.anchorLanded)
    }

    /// Updates whether the jump button is offered: real content extends below the visible bottom edge.
    private func refreshBelow() {
        guard let extent = tracker.extent else { return }
        let extends = ChatFollowRule.extendsBelow(distance: extent.distance)
        if extends != hasContentBelow { withAnimation(.snappy(duration: 0.2)) { hasContentBelow = extends } }
        if !extends, hasNewCard { hasNewCard = false }
    }

    // MARK: Paging in older rows

    /// Prepends the next page of older rows while the reader is still screens away from the top, and keeps what they
    /// look at exactly in place. Only at rest: the content grows above the viewport, and putting the offset right while a
    /// fling is in progress would stop its momentum. The offset is corrected in `onScrollGeometryChange` as soon as the
    /// taller content arrives (no animation), by the height the prepended rows added.
    private func loadEarlierIfNeeded(hasEarlier: Bool) {
        guard hasEarlier, tracker.isNearTop, tracker.hasScrolled, scrollPhase == .idle, tracker.prependBaseline == nil,
              .now >= tracker.cooldownUntil, let height = tracker.size?.contentHeight
        else { return }
        apply(.pagedEarlier)
        tracker.prependBaseline = height
        tracker.prependedAt = .now
        model.showEarlier()
    }

    /// Called with every geometry change: puts the offset right after a prepend, once the content has grown.
    private func compensatePrepend(_ extent: ScrollExtent) {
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
        tracker.cooldownTask?.cancel()
        tracker.cooldownTask = Task { @MainActor in
            try? await Task.sleep(for: Self.prependCooldown + .milliseconds(50))
            if !Task.isCancelled { loadEarlierIfNeeded(hasEarlier: model.hasEarlierRows) }
        }
    }
}
