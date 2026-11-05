import SwiftUI

/// Content height, bottom inset (composer) and container height (keyboard): what makes the end move.
nonisolated struct ScrollSize: Equatable {
    var contentHeight: CGFloat
    var bottomInset: CGFloat
    var containerHeight: CGFloat
}

/// The scroll size plus how far the view sits above the end. Every value is on the pixel grid of the display, so the
/// comparisons the scroll logic makes ("is the message where it belongs?") are exact and ordinary scrolling does not
/// flood the handler.
nonisolated struct ScrollExtent: Equatable {
    var size: ScrollSize
    var distance: CGFloat
    var offset: CGFloat

    init(_ geometry: ScrollGeometry, scale: CGFloat) {
        size = ScrollSize(
            contentHeight: geometry.contentSize.height, bottomInset: geometry.contentInsets.bottom,
            containerHeight: geometry.containerSize.height
        )
        distance = Self.snap(Self.distanceFromBottom(geometry), scale)
        offset = Self.snap(geometry.contentOffset.y, scale)
    }

    /// Points between the visible bottom edge and the end of the content (0 at the end, negative when overscrolled).
    /// The visible bottom is the container's, minus the bottom inset the composer occupies.
    static func distanceFromBottom(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY
    }

    /// `value` rounded to a whole pixel.
    static func snap(_ value: CGFloat, _ scale: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale
    }
}

/// Mutable scroll measurements that do not drive rendering.
final class ScrollTracker {
    /// How far (pt) real content extends below the visible bottom edge.
    var distance: CGFloat = 0
    var size: ScrollSize?
    var extent: ScrollExtent?
    var offset: CGFloat = 0
    /// Bottom of the real content (before the blank space of the last turn), in content coordinates.
    var realEnd: CGFloat?
    /// The turn a send is landing at the top (refined while at rest) and how often it was moved again.
    var anchoring: String?
    /// The loop that lands `anchoring` (one at a time; cancelled by a new send, the user's scrolling and the screen going away).
    var anchorTask: Task<Void, Never>?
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
    /// The wait that asks for the next page once the cooldown is over.
    var cooldownTask: Task<Void, Never>?

    func cancelTasks() {
        anchorTask?.cancel()
        anchorTask = nil
        anchoring = nil
        cooldownTask?.cancel()
        cooldownTask = nil
    }
}

/// One turn of the transcript. The last one reserves a minimum height of the whole scroll frame (what the composer
/// and keyboard may cover included), so that a send can scroll its user message to the top of the viewport while the
/// reply is still short, whatever the keyboard does afterwards: the blank space below a short reply is the turn's
/// minimum height minus the reply, so it shrinks in the very layout pass the reply grows in (no measured spacer
/// trailing behind), and the content never gets shorter than the reading position needs. It reports where the real
/// content of the turn ends.
struct TurnFill<Content: View>: View {
    let minHeight: CGFloat
    let topGap: CGFloat
    let scale: CGFloat
    /// Called with where the turn's real content starts and ends (`x`, `y`), in content coordinates.
    let onFrame: ((CGPoint) -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGPoint.self) { [scale] in
                let frame = $0.frame(in: .named(ChatTranscriptView.contentSpace))
                return CGPoint(x: ScrollExtent.snap(frame.minY, scale), y: ScrollExtent.snap(frame.maxY, scale))
            } action: { onFrame?($0) }
            .frame(minHeight: minHeight, alignment: .top)
            .padding(.top, topGap)
    }
}

/// Saves the draft whenever it changes. A leaf of its own so that reading `draft` (every keystroke) re-evaluates only
/// this empty view, not the whole chat screen.
struct DraftPersistence: View {
    let composer: ComposerViewModel
    let save: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: composer.draft) { save() }
    }
}
