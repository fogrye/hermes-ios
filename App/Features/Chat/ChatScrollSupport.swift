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

    init(size: ScrollSize, distance: CGFloat, offset: CGFloat) {
        self.size = size
        self.distance = distance
        self.offset = offset
    }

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

extension ScrollExtent {
    /// What is reported before a scroll view has settled; never a real measurement (a real one has a container height).
    nonisolated static let zero = ScrollExtent(
        size: ScrollSize(contentHeight: 0, bottomInset: 0, containerHeight: 0), distance: 0, offset: 0
    )
}

/// `onScrollGeometryChange` that starts reporting a moment after the scroll view has appeared. While a lazy stack lays out
/// for the first time, the height it reports (an estimate, then the measured rows) and the offset the initial anchor
/// picks change twice within one frame, which SwiftUI logs as a fault ("OnScrollGeometryChange tried to update multiple
/// times per frame"). The modifier's state belongs to the scroll view it is applied to, so a scroll view that replaces
/// another one (the transcript after its skeleton) settles on its own.
private struct SettledScrollGeometry: ViewModifier {
    nonisolated static let settleDelay = Duration.milliseconds(120)

    let scale: CGFloat
    let action: (ScrollExtent) -> Void
    @State private var isSettled = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: ScrollExtent.self) { [scale, isSettled] geometry in
                isSettled ? ScrollExtent(geometry, scale: scale) : .zero
            } action: { _, extent in
                if extent != .zero { action(extent) }
            }
            .task {
                try? await Task.sleep(for: Self.settleDelay)
                isSettled = true
            }
    }
}

extension View {
    func onSettledScrollGeometry(scale: CGFloat, action: @escaping (ScrollExtent) -> Void) -> some View {
        modifier(SettledScrollGeometry(scale: scale, action: action))
    }
}

/// Mutable scroll measurements that do not drive rendering.
final class ScrollTracker {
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
    /// The user has dragged the transcript since the last send (a request arriving then is not scrolled into view).
    var userMoved = false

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
