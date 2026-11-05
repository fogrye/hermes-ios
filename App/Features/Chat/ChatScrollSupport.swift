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
    /// How far (pt) content extends below the visible bottom edge.
    var distance: CGFloat = 0
    var size: ScrollSize?
    var extent: ScrollExtent?
    var offset: CGFloat = 0
    /// Where the message a send is landing starts, in content coordinates (`nil` until it reported).
    var anchorTop: CGFloat?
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
        cooldownTask?.cancel()
        cooldownTask = nil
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
