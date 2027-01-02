// swiftlint:disable file_length type_body_length - the controller owns the whole scroll model (follow, anchor, restore); the
// disclosure, geometry and position parts already live in extensions
import HermesChat
import HermesMarkdownUI
import SwiftUI
import UIKit

/// Whether the last row of a transcript is in front of the reader (`TranscriptViewController.endSignal`).
enum EndSignal: Equatable {
    /// The last row is on screen, the screen is shown and the app is in front.
    case visible
    /// The last row went out of sight (a scroll away, rows that arrived below).
    case hidden
    /// The screen is covered or left, or the app goes away.
    case left
}

/// What the SwiftUI side reads of the transcript's scroll state (the jump button) and the one thing it can ask for.
@MainActor
@Observable
final class TranscriptScrollState {
    /// The transcript follows its end (new content scrolls into view): see `ChatFollowRule`.
    var isFollowing = true
    /// Content extends below the viewport (the jump button shows).
    var hasContentBelow = false
    /// A side answer arrived while the end was out of sight: the jump button carries a badge until the reader gets there.
    var hasNewCard = false
    /// Scrolls to the latest content and follows it; set by the controller.
    @ObservationIgnored var jumpToBottom: () -> Void = {}
}

/// Everything the chat screen tells the transcript when it changes.
struct TranscriptInput {
    var items: [TranscriptCellItem]
    var hasEarlier: Bool
    /// Bumped on every message that reaches the transcript (a send, a queued message going out, a side question): the
    /// transcript jumps to the end and follows it, as `sendKind` says (see `ChatFollowRule.SendKind`).
    var sendCount: Int
    var sendKind: ChatFollowRule.SendKind
    /// Bumped when a turn begins in the chat, whoever sent its message (another client, or a turn already running when the chat
    /// opened): a transcript that follows its end arms the stop at the reply's top for it, as for a send. A group chat has no turns.
    var turnCount = 0
    /// The first block of the newest turn's reply (`nil` while it has no text): an armed stop follows the end until that block's
    /// top reaches the top of the viewport.
    var replyStartID: String?
    var newestRequestRowID: String?
    var sideCardCount: Int
    var jump: TranscriptJump?
    /// The safe area the transcript scrolls under: the navigation bar and what hangs under it, the composer and the keyboard.
    var insets: UIEdgeInsets
    var environment: TranscriptEnvironment
    /// Where the reader left this transcript, to open on instead of the end: taken by the first layout only (`consumeRestore`
    /// tells the screen it is used), so what the reader did meanwhile is never undone.
    var restore: TranscriptPosition?
    /// New content arrived below a restored position while the reader was away: the jump button carries a dot until the end
    /// is reached (a change to `true` is the event).
    var unreadBelow = false
}

/// The transcript: a bottom-anchored `UICollectionView` (not inverted: inversion breaks the system's scroll edge effects,
/// the scroll indicator, VoiceOver's order and the safe areas) that shows `TranscriptCellItem`s in hosting cells.
///
/// It replaces SwiftUI's `LazyVStack`, whose placements spun inside one graph update when a streaming reply grew below a
/// viewport sitting at the end (a hang of the whole screen on iOS 26.5). Here a cell is created for what is on screen only,
/// heights are measured once per item (`TranscriptLayout`), and an update touches exactly the cells whose item changed
/// (`reconfigureItems`, never a reload).
///
/// The scroll model is `ChatFollowRule`: the controller feeds it the offsets, distances and phases UIKit reports and moves
/// the view only through it (follow the end after opening and after a send until the turn's reply reaches the top, hold the
/// reading position otherwise, page in older rows while keeping what the reader sees at the same screen y).
@MainActor
final class TranscriptViewController: UIViewController, UICollectionViewDelegate {
    /// How many screens above the first visible row the next page of older rows is requested.
    private static let prefetchScreens: CGFloat = 3
    /// Space between the navigation bar and the top of the reply a send lands at the top.
    private static let anchorGap = Theme.Spacing.s
    /// Space kept between the end of the content and the composer.
    static let endMargin = Theme.Spacing.l
    /// How often opening a chat checks that the end is reached.
    private static let openTick = Duration.milliseconds(150)
    private let openGrace: Duration
    private let openLimit: Duration
    private let collapseGrace: Duration
    /// The time the paging throttle reads (tests move it instead of waiting).
    private let clock: () -> ContinuousClock.Instant
    /// The one spring of every disclosure: the rows' own content animates with the same duration (`FoldRow.duration`).
    private static let animatedToggle = FoldRow.duration

    let state: TranscriptScrollState
    let layout: TranscriptLayout
    private(set) var collectionView: TranscriptCollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!

    // Inputs as last given.
    private var items: [String: TranscriptCellItem] = [:]
    private var ids: [String] = []
    private var environment: TranscriptEnvironment?
    /// The row actions as given (the toggle among them marks the next update as a disclosure to animate). A group chat's
    /// transcript has none: its rows carry their own (`RoomCellContext`).
    private(set) var actions: ChatRowActions?
    private var toggleTurn: (String) -> Void = { _ in }
    private var hasEarlier = false
    private var insets = UIEdgeInsets.zero
    var showEarlier: () -> Void = {}
    var consumeJump: () -> Void = {}
    /// Told which item a cell was configured for (tests count them: a streamed batch must touch only the tail).
    var cellConfigured: ((String) -> Void)?
    /// Told which item a cell was filled with and whether it may fade in (tests check a row never fades in twice).
    var cellFilled: ((String, Bool) -> Void)?
    /// Items whose cells have been on screen. A row fades in the first time only: the reader scrolling back reuses cells,
    /// and a cell bound to a displayed item shows it settled. Forgotten when the item leaves the transcript.
    private var displayed: Set<String> = []

    // Scroll model.
    private var didInitialPin = false
    /// Where the reader left the chat, until the first layout takes it (`TranscriptInput.restore`).
    private var pendingRestore: TranscriptPosition?
    /// The row the view opened on and where its top is held, until the reader takes the view over (`keepRestoredPlace`).
    private var restoreHold: (id: String, offset: CGFloat, height: CGFloat?)?
    private var lastUnreadBelow = false
    /// Where the reader is, told whenever it is worth keeping (a scroll came to rest, the screen is left, the app goes to the
    /// background); the chat screen keeps it (`TranscriptPositionStore`). The closure holds the model weakly.
    var savePosition: (TranscriptPosition) -> Void = { _ in }
    /// The first layout took (or could not use) the position it was given.
    var consumeRestore: () -> Void = {}
    /// Whether the end of the transcript is in front of the reader (see `EndSignal`); the chat reads its messages as read
    /// from it (`ChatViewModel+ReadMark`). The closure holds the model weakly.
    var endSignal: (EndSignal) -> Void = { _ in }
    private var reportedEnd = false
    /// The screen is shown and the app is in front: what is at the end of the transcript is seen.
    private var isWatched = true
    /// Whether an entry is the same row after a reload (`row-12`, not the status line or a request card): only those can be a
    /// reading position, since the others are not there the next time.
    var isStableID: (String) -> Bool = { _ in true }
    /// The follow state is still the one of opening the chat (ends by itself once the layout has settled).
    private var followsFromOpen = true
    /// The stop rule of a send is armed: following the end stops once the reply (`replyStartID`) has reached the top of the
    /// viewport. Kept through the user's own scrolling (getting back to the end follows again with the same rule) and
    /// dropped once the reply has been at the top or the reader navigated elsewhere.
    private var replyStopArmed = false
    /// The reply start of the newest user message as last given.
    private var replyStartID: String?
    /// The entry whose top the end is followed up to: the reply start while the stop rule is armed.
    private var anchorID: String? { replyStopArmed ? replyStartID : nil }
    /// The user has dragged the transcript since the last send (a request arriving then is not scrolled into view).
    private var userMoved = false
    /// The user has touched the transcript at least once (nothing pages in on open or from layout changes alone).
    private var hasScrolled = false
    private var isAnimatingScroll = false
    private var glide: TranscriptEndGlide?
    /// With Reduce Motion the way to the end is not animated.
    var reducesMotion: () -> Bool = { UIAccessibility.isReduceMotionEnabled }
    private var isNearTop = false
    private var pagingSince: ContinuousClock.Instant?
    private var animateNextUpdate = false
    private var inRefresh = false
    /// A snapshot is being applied (the offset is not yet where the update puts it).
    private var isApplying = false
    /// Counts disclosure animations: only the last one to finish puts the layout's reach back.
    private var disclosureToken = 0
    /// An update that would pull the followed end up, kept back for `collapseGrace` (`hold`), and the task that applies it.
    private var heldItems: [TranscriptCellItem]?
    private var holdTask: Task<Void, Never>?

    /// The drag under way and the keyboard's resting frame in screen coordinates (`TranscriptViewController+Keyboard`).
    var keyboardDrag = TranscriptKeyboardDrag()
    var keyboardFrameOnScreen: CGRect?

    // Counters of the last input (a change is an event).
    private var hasSeenInput = false
    private var lastSendCount: Int?
    private var lastTurnCount: Int?
    private var lastRequestRowID: String?
    private var lastSideCardCount: Int?
    private var lastJumpToken: UUID?

    /// `openGrace` and `openLimit`: how long opening a chat keeps the end pinned at least and at most (see
    /// `ChatFollowRule.openSettled`); `collapseGrace`: how long a collapse is held while the end is followed (see
    /// `ChatFollowRule.holdsCollapse`); `clock`: what the paging throttle reads. The tests shorten and move them instead of
    /// sleeping through them.
    init(
        state: TranscriptScrollState,
        actions: ChatRowActions?,
        pixel: CGFloat,
        openGrace: Duration = ChatFollowRule.openGrace,
        openLimit: Duration = ChatFollowRule.openLimit,
        collapseGrace: Duration = ChatFollowRule.collapseGrace,
        clock: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.state = state
        self.actions = actions
        self.openGrace = openGrace
        self.openLimit = openLimit
        self.collapseGrace = collapseGrace
        self.clock = clock
        layout = TranscriptLayout(topPadding: Theme.Spacing.s, bottomPadding: Self.endMargin, pixel: pixel)
        super.init(nibName: nil, bundle: nil)
        state.jumpToBottom = { [weak self] in self?.jumpToBottom() }
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(appLeft), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(appReturned), name: UIApplication.didBecomeActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardFrameChanged), name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: View

    override func loadView() {
        let collection = TranscriptCollectionView(frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = .clear
        collection.contentInsetAdjustmentBehavior = .always
        collection.keyboardDismissMode = .interactive
        // A hosting cell does not inherit the screen's SwiftUI tint; the cell content sets it (`transcriptEnvironment`).
        collection.tintColor = UIColor(named: "AccentColor")
        collection.alwaysBounceVertical = true
        collection.allowsSelection = false
        collection.delegate = self
        collection.accessibilityIdentifier = "chat.transcript"
        // Edge effects stay `.automatic` (the system's own per OS: soft on iOS 26, frosted on iOS 27). The composer is a
        // SwiftUI safe-area bar over this collection and iOS 27 draws no bottom effect for it, so there it is `.soft`.
        if #available(iOS 27, *) { collection.bottomEdgeEffect.style = .soft }
        collection.willLayout = { [weak self] in self?.collectionWillLayout() }
        collection.didLayout = { [weak self] in self?.collectionDidLayout() }
        collection.safeAreaChanged = { [weak self] in self?.applyContentInset() }
        collectionView = collection
        view = collection

        let registration = UICollectionView.CellRegistration<TranscriptCollectionCell, String> { [weak self] cell, _, id in
            self?.configure(cell, id: id)
        }
        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collection) { collection, indexPath, id in
            collection.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.contentSizeCategoryChanged()
        }
    }

    private func configure(_ cell: TranscriptCollectionCell, id: String) {
        cellConfigured?(id)
        // A cell that is bound to an item decides once whether the item may fade in: only if it was never on screen. A row
        // that has been shown (and is back because the reader scrolled) never fades in again; a reconfigure keeps the
        // decision, so a fade under way is not cut short.
        if cell.boundID != id {
            cell.boundID = id
            cell.fadesIn = !displayed.contains(id)
        }
        cellFilled?(id, cell.fadesIn)
        fill(cell, id: id, fades: cell.fadesIn)
    }

    /// A cell that does not show its row's item is filled with it. A reconfigured row can end up in a cell UIKit does not
    /// show (seen on iOS 27 with an update that takes one row away and adds others), and the one on screen then keeps the old
    /// content, its hold menu with it: "Edit & Resend" tappable while a reply ran.
    private func refillIfStale(_ cell: TranscriptCollectionCell) {
        guard let id = cell.boundID, let item = items[id], cell.shownItem != item else { return }
        fill(cell, id: id, fades: cell.fadesIn)
    }

    private func fill(_ cell: TranscriptCollectionCell, id: String, fades: Bool = true, item override: TranscriptCellItem? = nil) {
        guard let item = override ?? items[id], let environment else {
            cell.contentConfiguration = nil
            return
        }
        let actions = actions
        let toggle = toggleTurn
        let viewport = markdownViewport
        cell.backgroundConfiguration = .clear()
        // The cell is a container (not an accessibility element, so VoiceOver reads the same as before): the identifier only
        // lets a UI test find a row's frame, e.g. to check that a rotation keeps the reader's row in place.
        cell.accessibilityIdentifier = "transcript.row.\(id)"
        cell.shownItem = item
        cell.contentConfiguration = UIHostingConfiguration {
            TranscriptCellContent(item: item, actions: actions, toggleTurn: toggle, fades: fades)
                .id(item.id)
                .transcriptEnvironment(environment)
                .environment(\.markdownViewport, viewport)
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
    }

    /// What blocks ask for the height of the window the transcript is in: one object, so the environment value keeps its identity.
    private lazy var markdownViewport = MarkdownViewport { [weak self] in self?.windowHeight }

    /// The height of the window (the screen's shape, not what the keyboard leaves): a block that would not fit a short,
    /// landscape window shrinks itself by it.
    private var windowHeight: CGFloat? {
        let height = view.window?.bounds.height ?? view.bounds.height
        return height > 0 ? height : nil
    }

    /// The height the cell of `id` will measure to once it shows the item as it is now, found on a cell of its own that sits
    /// invisibly in the collection (it inherits the same traits) and goes through the same fitting a live cell does. A
    /// reconfigured live cell only knows its new size in a layout pass of its own, after any animation block: asking it
    /// there gives the old height.
    private func measuredHeight(of id: String, item: TranscriptCellItem? = nil) -> CGFloat? {
        let width = layout.itemWidth
        guard width > 0, (item ?? items[id]) != nil, environment != nil else { return nil }
        let probe = TranscriptCollectionCell(frame: CGRect(x: 0, y: collectionView.contentOffset.y, width: width, height: 10))
        probe.alpha = 0
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = false
        fill(probe, id: id, item: item)
        collectionView.addSubview(probe)
        defer { probe.removeFromSuperview() }
        probe.layoutIfNeeded()
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        attributes.frame = CGRect(x: 0, y: 0, width: width, height: 10)
        return probe.preferredLayoutAttributesFitting(attributes).size.height
    }

    /// The type size changed: every height is stale, but the reader keeps their place. The rows keep the heights they had
    /// (provisional, `TranscriptMetrics.resetMeasurements`), the visible ones are measured again, and the row at the top
    /// of the screen goes back to the screen y it was at. While the end is followed the end stays put instead.
    private func contentSizeCategoryChanged() {
        endRestoreHold()
        let anchor = state.isFollowing ? nil : captureAnchor()
        layout.resetMeasurements()
        reconfigure(ids: ids)
        collectionView.layoutIfNeeded()
        restore(anchor)
    }

    /// Before the collection's first layout pass: start at the end. Without it the collection lays out (and measures) the top
    /// rows first and only then jumps to the end, doubling the work of opening a long chat, and the first frame would show
    /// the top.
    private func collectionWillLayout() {
        if didInitialPin {
            holdPlaceIfWidthChanged()
            return
        }
        guard collectionView.bounds.height > 0 else { return }
        boundsWidth = collectionView.bounds.width
        didInitialPin = true
        layout.adoptPendingIDs()
        let viewport = collectionView.bounds.height - insets.top - insets.bottom
        let content = layout.contentHeight(forViewport: max(0, viewport))
        let end = content + insets.bottom - collectionView.bounds.height
        let restored = restoredPlace(viewport: viewport, end: end)
        if pendingRestore != nil {
            pendingRestore = nil
            Task { @MainActor [consumeRestore] in consumeRestore() }
        }
        if let restored {
            // The reader left in the middle: the view opens on that row, in the first frame, and nothing follows the end.
            collectionView.contentOffset.y = restored.offset
            restoreHold = restored.hold
            Task { @MainActor [weak self, grace = openGrace] in
                try? await Task.sleep(for: grace)
                self?.endRestoreHold()
            }
            followsFromOpen = false
            state.isFollowing = false
            state.hasContentBelow = true
            return
        }
        collectionView.contentOffset.y = end
        startSettlingOpening()
    }

    /// The width the view was last laid out at.
    private var boundsWidth: CGFloat = 0
    private var widthHoldToken = 0
    /// The row at the top of what the reader sees and where its top is under that edge, as of the last layout pass: what a
    /// rotation holds in place. It is read in the pass *before* the width changes (`noteReaderPlace`): the bars change with
    /// the turn (a new inset arrives from SwiftUI before, in or after the pass that has the new width), so the edge the row
    /// is measured against cannot be taken from the pass that already has the new width.
    private var readerPlace: (id: String, offset: CGFloat, height: CGFloat)?
    /// How long the row at the top of the screen is held at its place after a rotation: the rows around it are measured again
    /// at the new width (provisional heights until then) and the bars change height, all in the layout passes of the turn.
    static let rotationHold = Duration.milliseconds(900)

    /// Remembers where the reader is at the end of a layout pass (after the pass has put a held row back), so the next pass
    /// that has another width finds the place as it was before the turn. Nothing is kept while the end is followed.
    private func noteReaderPlace() {
        guard !state.isFollowing else {
            readerPlace = nil
            return
        }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        // At the very top of the content the top padding is what is under the edge, not a row: the first row is the reader's.
        let top = layout.firstIndex(reaching: visibleTop)
            ?? (ids.first.flatMap { layout.frame(of: $0) }.map { visibleTop <= $0.minY } == true ? 0 : nil)
        guard var index = top, ids.indices.contains(index),
              var frame = layout.frame(of: ids[index])
        else {
            readerPlace = nil
            return
        }
        // A sliver of the row at the top (the reader has all but a few points of it behind them) is not what they are
        // reading: the row below it is held, and it keeps its screen y exactly. A row that rewraps at the new width cannot
        // keep a sliver in place anyway (it would have to show at least `minimumVisible` of itself).
        if frame.maxY - visibleTop < TranscriptRestore.minimumVisible, ids.indices.contains(index + 1),
           let next = layout.frame(of: ids[index + 1]) {
            index += 1
            frame = next
        }
        readerPlace = (ids[index], frame.minY - visibleTop, frame.height)
    }

    /// Whether the held place is the reader's own place before a turn of the phone (its hidden part scales with the row)
    /// rather than the opening's restored one.
    private var holdScalesWithRow = false

    /// The view got a different width (a rotation, a split): every measurement is stale (the layout drops them) and the reader
    /// keeps their place. The row that was at the top of the screen is held where it was, under the top of what the reader
    /// sees, until the rows have been measured again (`keepRestoredPlace` runs in every layout pass; the reader's own scroll
    /// ends it). A place already held (the opening's) stays the one held. A followed end needs nothing here: the re-pin puts
    /// the view at the end of the new content.
    private func holdPlaceIfWidthChanged() {
        let width = collectionView.bounds.width
        guard boundsWidth > 0, abs(width - boundsWidth) > 0.5 else { return }
        boundsWidth = width
        guard !state.isFollowing, !collectionView.isDragging else { return }
        // A fling that is still running stops: the rows under it are about to change height, and a held row cannot stay at its
        // place while the momentum carries the view on.
        if collectionView.isDecelerating { collectionView.setContentOffset(collectionView.contentOffset, animated: false) }
        if restoreHold == nil, let place = readerPlace {
            restoreHold = (place.id, place.offset, place.height)
            holdScalesWithRow = true
        }
        guard restoreHold != nil else { return }
        widthHoldToken += 1
        Task { @MainActor [weak self, token = widthHoldToken] in
            try? await Task.sleep(for: Self.rotationHold)
            guard let self, token == widthHoldToken else { return }
            endRestoreHold()
        }
    }

    // MARK: Updates

    /// Applies what the chat screen has now. Rows that did not change are not touched.
    func update(
        _ input: TranscriptInput, actions: ChatRowActions?, toggleTurn: @escaping (String) -> Void
    ) {
        loadViewIfNeeded()
        self.actions = actions.map(withAnimatedToggle)
        self.toggleTurn = { [weak self] id in
            self?.animateNextUpdate = true
            toggleTurn(id)
        }
        hasEarlier = input.hasEarlier
        let environmentChanged = environment != input.environment
        environment = input.environment
        setInsets(input.insets)
        // A message that is sent (a rewind among them) moves the end by its own rules, with no grace.
        let sends = hasSeenInput && lastSendCount != input.sendCount
        applyItems(input.items, reconfiguringAll: environmentChanged, mayHold: !sends)
        replyStartID = input.replyStartID
        if !didInitialPin, pendingRestore == nil { pendingRestore = input.restore }
        noteUnreadBelow(input.unreadBelow)
        handleEvents(input)
        refreshIfLaidOut()
    }

    private func withAnimatedToggle(_ actions: ChatRowActions) -> ChatRowActions {
        var actions = actions
        let toggle = actions.toggle
        actions.toggle = { [weak self] id in
            self?.animateNextUpdate = true
            toggle(id)
        }
        return actions
    }

    /// `new` is the safe area SwiftUI reports (bars, composer, keyboard). The collection absorbs the window's own safe area
    /// into its adjusted inset, which is what keeps it away from the cells (SwiftUI inside a hosting cell pads its content
    /// by the safe area it sees: a cell measured near the top of the window came out 116 pt taller than the same cell further
    /// down). The inset set here is what is left to add, so the adjusted inset is exactly `new`. An animated change of the
    /// composer (the swap with the voice bar) reaches here as one value per frame and is applied as it comes: the
    /// transcript follows the composer's glass in the same motion.
    private func setInsets(_ new: UIEdgeInsets) {
        guard new != insets else { return }
        insets = new
        applyContentInset()
    }

    private func applyContentInset() {
        let safe = collectionView.safeAreaInsets
        let inset = UIEdgeInsets(top: insets.top - safe.top, left: 0, bottom: insets.bottom - safe.bottom, right: 0)
        guard inset != collectionView.contentInset else { return }
        collectionView.contentInset = inset
        collectionView.verticalScrollIndicatorInsets = inset
        // The viewport changed (the keyboard, the composer): a short transcript sits lower or higher. The offset stays; only
        // following the end (see `refresh`) moves it.
        layout.invalidateLayout()
    }

    private func applyItems(_ new: [TranscriptCellItem], reconfiguringAll: Bool, mayHold: Bool = true) {
        var new = new
        var seen = Set<String>(minimumCapacity: new.count)
        if new.contains(where: { !seen.insert($0.id).inserted }) {
            seen.removeAll(keepingCapacity: true)
            new = new.filter { seen.insert($0.id).inserted }
        }
        let newIDs = new.map(\.id)
        var map = [String: TranscriptCellItem](minimumCapacity: new.count)
        var changed: [String] = []
        for item in new {
            map[item.id] = item
            if let old = items[item.id], old != item { changed.append(item.id) }
        }
        let structural = newIDs != ids
        let removal = structural && didInitialPin && Self.isRemoval(from: ids, to: newIDs)
        let animated = didInitialPin && ((animateNextUpdate && (structural || !changed.isEmpty)) || removal)
        animateNextUpdate = false
        let oldIDs = ids
        guard structural || !changed.isEmpty || reconfiguringAll else { cancelHold(); return }
        let eligible = mayHold && !animated && !reconfiguringAll
        if holds(new, old: oldIDs, map: map, changed: changed, eligible: eligible) { return }
        items = map

        // The layout must be consistent with the data source before the data source changes.
        collectionView.layoutIfNeeded()
        var motion = animated ? disclosureMotion(old: oldIDs, new: newIDs, changed: changed, removal: removal) : DisclosureMotion()
        if !animated, structural, didInitialPin { motion.joining = measuredJoiningRows(old: oldIDs, new: newIDs) }
        // While the end is followed it is the end that stays put (the offset follows the content in the same animation);
        // otherwise it is what the reader sees.
        let anchor = structural || (animated && !state.isFollowing) ? captureAnchor() : nil
        var snapshot: NSDiffableDataSourceSnapshot<Int, String>
        if structural {
            layout.setIDs(newIDs, heights: motion.joining)
            snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(newIDs)
            if newIDs.first != ids.first { pagingSince = nil }
        } else {
            snapshot = dataSource.snapshot()
        }
        snapshot.reconfigureItems(reconfiguringAll ? newIDs : changed)
        if structural { displayed.formIntersection(newIDs) }
        ids = newIDs
        let prepends = structural && newIDs.first != oldIDs.first
        let commit: () -> Void = { [self] in
            // The offset is only put right at the end of this: a page must not be requested from the one it is half-way to.
            isApplying = true
            defer { isApplying = false; layout.releaseHold() }
            if prepends, let anchor { layout.hold(anchor.id, atScreenY: anchor.screenY) }
            if !motion.changing.isEmpty { layout.setHeights(motion.changing) }
            dataSource.apply(snapshot, animatingDifferences: animated)
            collectionView.layoutIfNeeded()
            for case let cell as TranscriptCollectionCell in collectionView.visibleCells { refillIfStale(cell) }
            restore(anchor)
        }
        guard animated else {
            UIView.performWithoutAnimation(commit)
            return
        }
        runDisclosure(motion, commit: commit)
    }

    /// Whether `new` is `old` with some rows taken out (an answered card, an undone turn) and nothing else changed.
    private static func isRemoval(from old: [String], to new: [String]) -> Bool {
        guard new.count < old.count else { return false }
        var next = new.startIndex
        for id in old where next < new.endIndex && new[next] == id { next += 1 }
        return next == new.endIndex
    }

    private func reconfigure(ids: [String]) {
        guard !ids.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(ids)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: Keeping the reader's place

    private struct Anchor {
        let id: String
        /// Where the item's top is on screen relative to the visible area's top edge.
        let screenY: CGFloat
    }

    /// The item at the top of what the reader sees and where it is on screen.
    private func captureAnchor() -> Anchor? {
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        guard let index = layout.firstIndex(reaching: visibleTop), ids.indices.contains(index),
              let frame = layout.frame(of: ids[index])
        else { return nil }
        return Anchor(id: ids[index], screenY: frame.minY - collectionView.contentOffset.y)
    }

    /// Puts the offset right so that the anchor item is at the same screen y as before (a prepend of older rows, a row
    /// above that changed height). A view that is being dragged or is decelerating is moved through the layout
    /// (`contentOffsetAdjustment`, what self-sizing cells use), which keeps the momentum; setting the offset would end it.
    private func restore(_ anchor: Anchor?) {
        guard let anchor, let frame = layout.frame(of: anchor.id), collectionView.contentSize.height > viewportHeight else { return }
        let target = min(frame.minY - anchor.screenY, maxOffset)
        let delta = target - collectionView.contentOffset.y
        guard abs(delta) > ChatFollowRule.settled else { return }
        if collectionView.isDragging || collectionView.isDecelerating {
            layout.shiftOffset(by: delta)
        } else {
            collectionView.contentOffset.y = target
        }
    }

    // MARK: Events from the chat screen

    private func handleEvents(_ input: TranscriptInput) {
        defer {
            lastSendCount = input.sendCount
            lastTurnCount = input.turnCount
            lastRequestRowID = input.newestRequestRowID
            lastSideCardCount = input.sideCardCount
            hasSeenInput = true
        }
        if hasSeenInput {
            if lastSendCount != input.sendCount { landSentMessage(input.sendKind) }
            // A turn began that this screen did not send (another client's, or one already running when the chat opened): while
            // the end is followed the stop is armed for its reply too. A stop a send armed stays, and a reader who is away from
            // the end is neither pulled nor given one.
            if lastTurnCount != input.turnCount, ChatFollowRule.turnArmsReplyStop(isFollowing: state.isFollowing) { replyStopArmed = true }
            if lastRequestRowID != input.newestRequestRowID { revealRequest(input.newestRequestRowID) }
            if let lastCount = lastSideCardCount, input.sideCardCount > lastCount { noteSideCard() }
        }
        if let jump = input.jump, jump.token != lastJumpToken {
            lastJumpToken = jump.token
            reveal(jump)
            Task { @MainActor [consumeJump] in consumeJump() }
        }
    }

    // MARK: Following

    /// Opening a chat follows the end until the rows measured as they came into view have settled and the end is really
    /// reached (see `ChatFollowRule.openSettled`); the layout re-pins on every change in the meantime.
    private func startSettlingOpening() {
        let start = ContinuousClock.now
        Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: Self.openTick)
                guard let self, followsFromOpen else { return }
                if ChatFollowRule.openSettled(
                    elapsed: .now - start, distance: extent.distance, grace: openGrace, limit: openLimit
                ) {
                    followsFromOpen = false
                    apply(.openSettled(atEnd: ChatFollowRule.isAtEnd(distance: extent.distance)))
                    return
                }
            }
        }
    }

    /// The jump button: scroll to the latest content and follow it until the user scrolls away. The stop rule of the turn
    /// stays as it was: a reply that has not reached the top yet still stops the following there.
    func jumpToBottom() {
        endRestoreHold()
        followsFromOpen = false
        apply(.jumpTapped)
        scrollToEnd(animated: true)
    }

    private func apply(_ event: ChatFollowRule.Event) {
        let next = ChatFollowRule.following(state.isFollowing, after: event)
        guard next != state.isFollowing else { return }
        followsFromOpen = false
        state.isFollowing = next
        if next { state.hasNewCard = false }
    }

    /// A side answer (`/btw`, `/background`) arrived. While the transcript follows its end the card is in view; otherwise it
    /// sits below what the reader sees, and the jump button says so until the end is reached.
    private func noteSideCard() {
        guard !state.isFollowing, !state.hasNewCard else { return }
        state.hasNewCard = true
    }

    /// A request that arrives while nothing follows the end (a reply streaming below a sent message that has landed) would
    /// sit under the composer and the keyboard, and the turn waits for the answer. The view is scrolled to the end once (the
    /// card is the newest row), unless the reader has moved the transcript since the send: then the jump button (with its
    /// dot) stays the way to it. The follow state is not touched.
    private func revealRequest(_ id: String?) {
        guard id != nil, !state.isFollowing, !userMoved else { return }
        Task { @MainActor [weak self] in
            // Twice: the card's own height is only known once its cell has been laid out.
            for delay in [150, 500] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, !state.isFollowing, !userMoved else { return }
                scrollToEnd(animated: true)
            }
        }
    }

    /// "Show in Chat" (the artifacts sheet): the transcript stops following and scrolls to the entry, as the reader's own
    /// scrolling would; the jump button brings the end back.
    private func reveal(_ jump: TranscriptJump) {
        endRestoreHold()
        followsFromOpen = false
        replyStopArmed = false
        userMoved = true
        apply(.userScrolled)
        guard let frame = layout.frame(of: jump.entryID) else { return }
        let target = min(frame.minY - collectionView.adjustedContentInset.top, maxOffset)
        scroll(toOffset: target, animated: abs(target - collectionView.contentOffset.y) < collectionView.bounds.height * 2)
    }

    // MARK: Refreshing

    private func collectionDidLayout() {
        guard didInitialPin else { return }
        keepRestoredPlace()
        noteReaderPlace()
        refresh()
    }

    private func refreshIfLaidOut() {
        guard didInitialPin else { return }
        refresh()
    }

    /// Everything that depends on the scroll position or the content's size, after any change of either: pages in older rows,
    /// lands the reply of a send, updates the jump button and, while following at rest, puts the view back at the end.
    /// While a snapshot is being applied the re-pin still runs (a disclosure's offset follows the end inside its animation),
    /// but the landing waits for the end of the update: the offset is put right there (`restore`), which would undo a landing
    /// made in a layout pass in the middle of it and leave the view short of the reply with nothing following.
    private func refresh() {
        guard !inRefresh else { return }
        inRefresh = true
        defer { inRefresh = false }
        let e = extent
        isNearTop = e.offset < e.container * Self.prefetchScreens
        loadEarlierIfNeeded()
        if !isApplying { landIfReached(e) }
        repinIfFollowing()
        // A re-pin that scrolled to the landing offset lands the reply in the same pass.
        if !isApplying { landIfReached(extent) }
        refreshBelow(distance: extent.distance)
        noteEnd()
    }

    /// Puts the view back at the end while following, at rest, and short of it (see `ChatFollowRule.repinTarget`).
    private func repinIfFollowing() {
        let e = extent
        // Content that measured shorter than its estimate while a scroll to the end was under way leaves the view past the
        // end: at rest it comes back (a scroll view only clamps what the user does).
        if e.distance < -ChatFollowRule.settled, phase == .idle || phase == .animating, !collectionView.isDragging {
            collectionView.contentOffset.y = maxOffset
            return
        }
        guard let target = ChatFollowRule.repinTarget(
            isFollowing: state.isFollowing, phase: phase, offset: e.offset, distance: e.distance, landingOffset: landingOffset
        ) else { return }
        collectionView.contentOffset.y = target
    }

    /// The reply sits at the top: stop following, it streams below without moving the view. Cells far from the viewport
    /// only have provisional heights, so the reply only counts as landed once the content really reaches that far
    /// (`ChatFollowRule.hasLanded`). A reader who is away from the end and scrolled past the reply's top has used the stop
    /// up (nothing follows, nothing moves): it is not armed any more when they come back to the end.
    private func landIfReached(_ e: (offset: CGFloat, distance: CGFloat, container: CGFloat)) {
        guard let limit = landingOffset,
              ChatFollowRule.hasLanded(offset: e.offset, distance: e.distance, landingOffset: limit)
        else { return }
        replyStopArmed = false
        guard state.isFollowing else { return }
        if let hold = ChatFollowRule.landingHold(offset: e.offset, landingOffset: limit) {
            collectionView.contentOffset.y = hold
        }
        apply(.anchorLanded)
    }

    /// Updates whether the jump button is offered: real content extends below the visible bottom edge and the end is not
    /// followed. While it is followed the view is about to be put back at the end (content that just grew is "below" for a
    /// pass), so the state does not flip back and forth with every streamed batch.
    private func refreshBelow(distance: CGFloat) {
        let below = ChatFollowRule.hasContentBelow(current: state.hasContentBelow, distance: distance, isFollowing: state.isFollowing)
        if below != state.hasContentBelow { state.hasContentBelow = below }
        if !below, state.hasNewCard { state.hasNewCard = false }
    }

    // MARK: Paging in older rows

    /// Requests the next page of older rows while the reader is still screens away from the top, also in the middle of a
    /// fling: a page that only came at rest would let a back-to-back fling run into the top of the loaded rows and bounce.
    /// The page arrives as an update, which keeps what the reader looks at at the same screen y (`restore`); while the view
    /// is moving that goes through the layout (`TranscriptLayout.shiftOffset`), which keeps the momentum.
    private func loadEarlierIfNeeded() {
        guard hasEarlier, isNearTop, hasScrolled, !isApplying else { return }
        if let since = pagingSince, clock() - since < .seconds(2) { return }
        apply(.pagedEarlier)
        pagingSince = clock()
        showEarlier()
    }

    // MARK: UIScrollViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        endRestoreHold()
        stopGlide()
        isAnimatingScroll = false
        hasScrolled = true
        // A touch alone changes nothing: whether the user's scroll stops following (or brings it back) is decided by where
        // it takes the content (`scrollViewDidScroll`), so a tap, a bounce at the end or a keyboard drag that leaves the
        // content where it is never loses the end.
        userMoved = true
        keyboardDragBegan()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard didInitialPin else { return }
        // The finger moved the content away from the end (a fling the finger left behind is the user's too, wherever it
        // began), or brought it back.
        if let event = ChatFollowRule.scrollEvent(phase: phase, distance: extent.distance, isFollowing: state.isFollowing) {
            apply(event)
        }
        refresh()
        keyboardDragMoved()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        keyboardDrag = TranscriptKeyboardDrag()
        if !decelerate { scrollDidSettle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        scrollDidSettle()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isAnimatingScroll = false
        scrollDidSettle()
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        endRestoreHold()
        stopGlide()
        hasScrolled = true
        userMoved = true
        apply(.userScrolled)
        return true
    }

    private func scrollDidSettle() {
        loadEarlierIfNeeded()
        // A programmatic scroll that ended short of a still-growing end is finished off once the view is at rest.
        repinIfFollowing()
        reportPosition()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if glide != nil { finishGlide() }
        reportPosition()
        noteWatched(false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        noteWatched(true)
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool { false }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard ids.indices.contains(indexPath.item) else { return }
        displayed.insert(ids[indexPath.item])
        if let cell = cell as? TranscriptCollectionCell { refillIfStale(cell) }
    }
}

/// The reading position: where the reader is, in rows that survive a relaunch (`TranscriptPosition`), and the place the view
/// opens on when the reader left in the middle.
extension TranscriptViewController {
    /// Where the reader is now: at the end (following it, or resting within the margin of it), or the row at the top of the
    /// screen with the stable rows before it. `nil` while there is nothing to tell (not laid out yet, or no stable row among
    /// those before the top of the screen).
    func currentPosition() -> TranscriptPosition? {
        guard didInitialPin, !ids.isEmpty else { return nil }
        let lastID = ids.last(where: isStableID)
        if state.isFollowing || ChatFollowRule.isAtEnd(distance: extent.distance) { return .end(lastID: lastID) }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        guard let first = layout.firstIndex(reaching: visibleTop) else { return nil }
        let anchors = TranscriptRestore.anchors(
            ids: ids, first: first, visibleTop: visibleTop, isStable: isStableID, frame: { layout.frame(of: $0) }
        )
        return anchors.isEmpty ? nil : TranscriptPosition(anchors: anchors, lastID: lastID)
    }

    /// Tells the screen where the reader is.
    func reportPosition() {
        if let position = currentPosition() { savePosition(position) }
    }

    @objc private func appLeft() {
        reportPosition()
        noteWatched(false)
    }

    @objc private func appReturned() {
        noteWatched(true)
    }

    /// Tells the screen when the last row comes into the reader's sight or leaves it (`endSignal`).
    private func noteEnd() {
        let visible = isWatched && didInitialPin && !ids.isEmpty && ChatFollowRule.isAtEnd(distance: extent.distance)
        guard visible != reportedEnd else { return }
        reportedEnd = visible
        endSignal(visible ? .visible : .hidden)
    }

    private func noteWatched(_ watched: Bool) {
        guard watched != isWatched else { return }
        isWatched = watched
        if watched {
            if didInitialPin { noteEnd() }
        } else {
            reportedEnd = false
            endSignal(.left)
        }
    }

    /// Where the view opens when the reader left in the middle: the content offset that puts the saved row back at its place on
    /// screen, and that row with the place to hold it at (`keepRestoredPlace`). `nil` when the transcript opens at its end
    /// (nothing saved, the rows are gone, a transcript that fits the screen, or a place within the margin of the end).
    private func restoredPlace(
        viewport: CGFloat, end: CGFloat
    ) -> (offset: CGFloat, hold: (id: String, offset: CGFloat, height: CGFloat?))? {
        guard let position = pendingRestore, !position.isAtEnd, !ids.isEmpty, layout.metrics.total > viewport,
              let target = TranscriptRestore.target(for: position, topInset: insets.top, frame: { layout.frame(of: $0) })
        else { return nil }
        let offset = min(max(target.contentOffset, -insets.top), end)
        guard end - offset > ChatFollowRule.belowThreshold else { return nil }
        return (offset, (target.id, target.saved + target.contentOffset - offset, target.height))
    }

    /// The row the view opened on is measured when it is first laid out, and a row that starts above the screen moves the offset
    /// by its change so that what is below it stays put (`TranscriptLayout.offsetAdjustment`): right for rows that scroll into
    /// view, but the restored row is put by its top, where the reader saw it. Until the reader moves the transcript (or the
    /// opening settles) its top goes back to where it was (kept `minimumVisible` into the screen when the row turned out
    /// shorter than was estimated), in the layout pass that measured it, before anything is drawn.
    private func keepRestoredPlace() {
        guard restoreHold != nil else { return }
        // The end is followed (the reader came back to it, or the view is short of the content after a turn): the re-pin owns
        // the offset. Held place and re-pin each move it in the layout pass the other one causes, which never settles.
        if state.isFollowing {
            endRestoreHold()
            return
        }
        guard let hold = restoreHold, !collectionView.isDragging, !collectionView.isDecelerating,
              let frame = layout.frame(of: hold.id)
        else { return }
        var wanted = TranscriptRestore.place(saved: hold.offset, savedHeight: hold.height, height: frame.height)
        if holdScalesWithRow, hold.offset < 0, let old = hold.height, old > 0 {
            // A turn of the phone rewraps the row at the top: the part of it behind the reader is the same share of it, not
            // the same number of points (a paragraph of 8 lines that has 4 now). Rows that keep their height come out exactly
            // where they were.
            wanted = max(hold.offset * frame.height / old, TranscriptRestore.lowestOffset(forHeight: frame.height))
        }
        let y = frame.minY - (collectionView.contentOffset.y + collectionView.adjustedContentInset.top)
        // Never past the end: the re-pin brings a view that is past it back, and the two would undo each other's move in every
        // layout pass they cause.
        let target = min(collectionView.contentOffset.y + y - wanted, maxOffset)
        if abs(target - collectionView.contentOffset.y) > ChatFollowRule.settled { collectionView.contentOffset.y = target }
    }

    /// The reader (or a send, the jump button, a change of type size) takes the view over: the opening place is not held.
    private func endRestoreHold() {
        restoreHold = nil
        holdScalesWithRow = false
    }

    /// Content that arrived below a restored position while the reader was away: the jump button carries the dot until the end
    /// is reached (`refreshBelow` takes it away then).
    private func noteUnreadBelow(_ unread: Bool) {
        defer { lastUnreadBelow = unread }
        guard unread, !lastUnreadBelow, didInitialPin, !state.isFollowing, !state.hasNewCard else { return }
        state.hasNewCard = true
    }
}

/// A collection view that tells its owner when it has laid out: cells measured, heights changed, the view resized. The owner
/// puts the offset right in the same layout transaction, before anything is drawn.
final class TranscriptCollectionView: UICollectionView {
    var willLayout: (() -> Void)?
    var didLayout: (() -> Void)?
    var safeAreaChanged: (() -> Void)?
    /// Tests drive a drag without a finger: while set, the view reports `isDragging` as this.
    var forcedDragging: Bool?
    /// ... and the finger's way down the screen (the content going toward older messages) as this.
    var forcedTranslation: CGFloat?

    override var isDragging: Bool { forcedDragging ?? super.isDragging }

    /// How far the finger has moved down the screen since the drag began (negative: up).
    var dragTranslation: CGFloat { forcedTranslation ?? panGestureRecognizer.translation(in: self).y }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        safeAreaChanged?()
    }

    override func layoutSubviews() {
        willLayout?()
        super.layoutSubviews()
        didLayout?()
    }
}

/// A transcript cell. It measures its hosted SwiftUI content at the width the layout gives it: the default fitting of a
/// hosting configuration asks for the content's ideal width, and a paragraph is then one line 3500 pt wide.
final class TranscriptCollectionCell: UICollectionViewCell {
    /// The item this cell was last bound to, and whether that item may fade in (it had not been on screen before). Set
    /// when the cell is bound to an item; a reconfigure of the same item keeps both, so a fade under way is not cut.
    var boundID: String?
    var fadesIn = true
    /// The item the cell's content was last made from.
    var shownItem: TranscriptCellItem?

    override func prepareForReuse() {
        super.prepareForReuse()
        boundID = nil
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        let attributes = layoutAttributes.copy() as? UICollectionViewLayoutAttributes ?? layoutAttributes
        let width = layoutAttributes.size.width
        let fitted = contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        attributes.size = CGSize(width: width, height: fitted.height)
        return attributes
    }
}

/// Disclosure motion: what a tap that opens or closes a row measures and animates (see `applyItems`).
extension TranscriptViewController {
    // MARK: Disclosure motion

    /// How many joining rows an update measures ahead (`measuredJoiningRows`).
    private static let measuredJoinLimit = 6

    /// What a disclosure (or a row that appears or leaves by a tap) changes, measured before anything moves.
    private struct DisclosureMotion {
        /// Rows on screen whose height is about to change, with the height their cell will measure to.
        var changing: [String: CGFloat] = [:]
        /// Rows that join with their measured height.
        var joining: [String: CGFloat] = [:]
        /// How far rows below slide in total (the reach of the layout during the animation).
        var slide: CGFloat = 0
    }

    /// The heights a tap's update needs: a changed row is measured on a cell of its own (`measuredHeight`), so the layout can
    /// animate to the true height instead of learning it a pass after the animation.
    private func disclosureMotion(old: [String], new: [String], changed: [String], removal: Bool) -> DisclosureMotion {
        var motion = DisclosureMotion()
        let visible = Set(collectionView.indexPathsForVisibleItems.compactMap { old.indices.contains($0.item) ? old[$0.item] : nil })
        if removal {
            let kept = Set(new)
            for id in old where !kept.contains(id) { motion.slide += layout.frame(of: id)?.height ?? 0 }
            return motion
        }
        for id in changed where visible.contains(id) {
            guard let height = measuredHeight(of: id), let current = layout.frame(of: id)?.height else { continue }
            motion.changing[id] = height
            motion.slide += abs(height - current)
        }
        let existing = Set(old)
        for id in new where !existing.contains(id) {
            guard let height = measuredHeight(of: id) else { continue }
            motion.joining[id] = height
            motion.slide += height
        }
        return motion
    }

    /// The measured heights of the few cheap rows (a message, a tool or reasoning header, the status line: not Markdown
    /// blocks, which stream in by the dozen) that join a transcript in an update that is not animated. A row that joined at
    /// the estimate would be measured a pass later and move everything below it, or the followed end, by the difference
    /// (the end of a regenerated chat moved by the height of the status line).
    private func measuredJoiningRows(old: [String], new: [String]) -> [String: CGFloat] {
        let existing = Set(old)
        let joining = new.filter { !existing.contains($0) }
        guard !joining.isEmpty, joining.count <= Self.measuredJoinLimit else { return [:] }
        // A block of a reply streams in by the dozen: with one among the joiners nothing is measured ahead, so look before
        // measuring (each measurement is a layout pass on a cell of its own).
        let hasBlock = joining.contains { id in
            guard let item = items[id] else { return false }
            if case .block = item.content { return true }
            return false
        }
        guard !hasBlock else { return [:] }
        var heights: [String: CGFloat] = [:]
        for id in joining {
            if let height = measuredHeight(of: id) { heights[id] = height }
        }
        return heights
    }

    /// Runs `commit` in a spring with no bounce (SwiftUI's `.smooth`, which the rows' own content animates with). Rows that
    /// come into view because of it start at their old places (`TranscriptLayout.initialLayoutAttributesForAppearingItem`),
    /// and the ones that slide out stay until they got there (`overscan`). With Reduce Motion a row that changes height
    /// takes its new height at once and only its content crossfades (the rows' transitions are opacity-only then).
    private func runDisclosure(_ motion: DisclosureMotion, commit: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled, !motion.changing.isEmpty {
            UIView.performWithoutAnimation(commit)
            return
        }
        disclosureToken &+= 1
        let token = disclosureToken
        // The cells that change height clip while they do: content that fades out as the row shrinks must not draw over the
        // row that slides up under it.
        let clipped = motion.changing.keys.compactMap { id in dataSource.indexPath(for: id).flatMap { collectionView.cellForItem(at: $0) } }
        for cell in clipped {
            cell.clipsToBounds = true
            cell.contentView.clipsToBounds = true
        }
        layout.beginMotion()
        if motion.slide > 0 {
            layout.overscan = motion.slide + 1
            layout.invalidateLayout()
        }
        UIView.animate(
            springDuration: Self.animatedToggle, bounce: 0, initialSpringVelocity: 0, delay: 0, options: [.allowUserInteraction],
            animations: commit,
            completion: { [weak self] _ in
                for cell in clipped {
                    cell.clipsToBounds = false
                    cell.contentView.clipsToBounds = false
                }
                guard let self, token == disclosureToken else { return }
                layout.endMotion()
                guard layout.overscan != 0 else { return }
                layout.overscan = 0
                layout.invalidateLayout()
            }
        )
    }

    // MARK: Holding a collapse while following

    /// Whether applying this update would pull the followed end up: a row on screen or below it gets shorter (the streaming
    /// reasoning that collapses into its "Thought for 4s" row, a tool group that folds) or the status line goes, by more than
    /// what joins (`ChatFollowRule.holdsCollapse`). Measured on probe cells with the new items before anything changes. Never
    /// when the update brings the reply's text (it only grows), takes any other row away (a rewound turn, an answered card:
    /// those have their own motion) or changes streamed reasoning text (nothing to measure).
    private func shortensFollowedEnd(old: [String], new: [String], map: [String: TranscriptCellItem], changed: [String]) -> Bool {
        guard didInitialPin, !followsFromOpen, !isApplying, state.isFollowing, phase == .idle else { return false }
        let kept = Set(new)
        let removed = old.filter { !kept.contains($0) }
        guard removed.allSatisfy({ $0 == TranscriptCellItem.statusID }) else { return false }
        let existing = Set(old)
        let joining = new.filter { !existing.contains($0) }
        let bringsText = joining.contains { id in
            if case .block = map[id]?.content { true } else { false }
        }
        let shortening = changed.filter { id in
            guard let before = items[id], let after = map[id] else { return false }
            return before.mayShorten(to: after)
        }
        guard !bringsText, !removed.isEmpty || !shortening.isEmpty else { return false }
        collectionView.layoutIfNeeded()
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        var net: CGFloat = 0
        for id in removed {
            if let frame = layout.frame(of: id), frame.maxY > visibleTop { net -= frame.height }
        }
        for id in shortening {
            guard let frame = layout.frame(of: id), frame.maxY > visibleTop, let height = measuredHeight(of: id, item: map[id])
            else { continue }
            net += height - frame.height
        }
        for id in joining {
            net += measuredHeight(of: id, item: map[id]) ?? 0
        }
        return ChatFollowRule.holdsCollapse(isFollowing: true, phase: phase, netChange: net)
    }

    /// Holds `new` back when it would pull the followed end up (`eligible`: a plain update, not a flush or a disclosure);
    /// otherwise it replaces whatever was held, or drops it when it is what is on screen already.
    private func holds(
        _ new: [TranscriptCellItem], old: [String], map: [String: TranscriptCellItem], changed: [String], eligible: Bool
    ) -> Bool {
        guard eligible, shortensFollowedEnd(old: old, new: new.map(\.id), map: map, changed: changed) else {
            cancelHold()
            return false
        }
        hold(new)
        return true
    }

    /// Keeps `new` back for `collapseGrace`: what follows a collapse within a few frames (the tool row that joins, the status
    /// line a moment later) then lands in the same update, so the followed end does not move down and up again. A newer
    /// update replaces the held one (`applyItems` decides again against what is on screen).
    private func hold(_ new: [TranscriptCellItem]) {
        heldItems = new
        guard holdTask == nil else { return }
        holdTask = Task { @MainActor [weak self, grace = collapseGrace] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled else { return }
            self?.flushHold()
        }
    }

    /// Applies the held update now: the hold's task does it after the grace; the tests call it instead of waiting.
    func flushHold() {
        holdTask?.cancel()
        holdTask = nil
        guard let held = heldItems else { return }
        heldItems = nil
        applyItems(held, reconfiguringAll: false, mayHold: false)
        refreshIfLaidOut()
    }

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        heldItems = nil
    }

}

/// What the scroll rules read of the collection: offsets, distances, the phase and the landing position.
extension TranscriptViewController {
    // MARK: Geometry

    private var scale: CGFloat { max(1, traitCollection.displayScale) }

    private func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

    private var viewportHeight: CGFloat {
        max(0, collectionView.bounds.height - collectionView.adjustedContentInset.top - collectionView.adjustedContentInset.bottom)
    }

    /// The largest content offset: the end of the content above the bottom inset.
    private var maxOffset: CGFloat {
        max(
            -collectionView.adjustedContentInset.top,
            collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height
        )
    }

    /// `offset` is the content offset, `distance` how far real content extends below the visible bottom edge (0 at the end,
    /// negative when overscrolled): the measurements `ChatFollowRule` works with.
    private var extent: (offset: CGFloat, distance: CGFloat, container: CGFloat) {
        let view = collectionView!
        let distance = view.contentSize.height + view.adjustedContentInset.bottom - (view.contentOffset.y + view.bounds.height)
        return (snap(view.contentOffset.y), snap(distance), view.bounds.height)
    }

    /// The scroll view's phase in the vocabulary of `ChatFollowRule`.
    private var phase: ScrollPhase {
        if collectionView.isDragging { return .interacting }
        if collectionView.isDecelerating { return .decelerating }
        if isAnimatingScroll { return .animating }
        if collectionView.isTracking { return .tracking }
        return .idle
    }

    /// Content offset at which the landing message sits at the top, below the navigation bar.
    private var landingOffset: CGFloat? {
        guard let id = anchorID, let frame = layout.frame(of: id), let item = items[id] else { return nil }
        return ChatFollowRule.landingOffset(
            messageTop: snap(frame.minY + item.gap), gap: Self.anchorGap, topInset: collectionView.adjustedContentInset.top
        )
    }

    private func scroll(toOffset offset: CGFloat, animated: Bool) {
        stopGlide()
        if animated {
            isAnimatingScroll = true
            // The horizontal offset is -(left safe inset), the one that centres the column: x 0 shifts the whole column left
            // by the inset (a phone turned to landscape after the reader scrolled up, then jumped to the end).
            collectionView.setContentOffset(CGPoint(x: -collectionView.adjustedContentInset.left, y: offset), animated: true)
        } else {
            collectionView.contentOffset.y = offset
        }
    }

    /// Scrolls to the end of the content by offset (see `ChatFollowRule.endTarget`). While a sent message is landing, the end
    /// is only followed as far as that message at the top.
    private func scrollToEnd(animated: Bool) {
        let e = extent
        guard let target = ChatFollowRule.endTarget(offset: e.offset, distance: e.distance, landingOffset: landingOffset)
        else { return }
        guard animated, !reducesMotion() else {
            scroll(toOffset: target, animated: false)
            return
        }
        stopGlide()
        isAnimatingScroll = true
        glide = TranscriptEndGlide(stopsAtReply: landingOffset != nil) { [weak self] glide, elapsed in
            guard let self else { return glide.stop() }
            glideFrame(glide, elapsed: elapsed)
        }
    }

    private func glideFrame(_ glide: TranscriptEndGlide, elapsed: CFTimeInterval) {
        // Landed on the way (`landIfReached`): the view stays where the reply is.
        if glide.stopsAtReply, landingOffset == nil { return finishGlide() }
        let e = extent
        let end = min(e.offset + e.distance, landingOffset ?? .greatestFiniteMagnitude)
        let next = glide.step(from: collectionView.contentOffset.y, to: end, elapsed: elapsed)
        // x: -(left safe inset) centres the column (see `scroll`).
        collectionView.contentOffset = CGPoint(x: -collectionView.adjustedContentInset.left, y: next.offset)
        if next.done { finishGlide() }
    }

    private func stopGlide() {
        guard let glide else { return }
        glide.stop()
        self.glide = nil
        isAnimatingScroll = false
    }

    private func finishGlide() {
        stopGlide()
        scrollDidSettle()
    }

    /// A message arrives. Unless it is a queued one that went out by itself while the reader reads, the transcript jumps to
    /// the end and follows it (the new message, thinking, tool rows and the reply fill in right above the composer), and the
    /// stop rule is armed for the turn: following ends when the top of the reply has risen to the top of the viewport; from
    /// there the reply streams below it and the view stays put. Nothing is reserved below the reply: a chat shorter than
    /// the screen just fills up.
    private func landSentMessage(_ kind: ChatFollowRule.SendKind) {
        endRestoreHold()
        followsFromOpen = false
        let following = state.isFollowing
        replyStopArmed = ChatFollowRule.sendArmsReplyStop(kind, isFollowing: following)
        guard ChatFollowRule.sendFollows(kind, isFollowing: following) else { return }
        userMoved = false
        apply(.sent)
    }
}
// swiftlint:enable file_length type_body_length
