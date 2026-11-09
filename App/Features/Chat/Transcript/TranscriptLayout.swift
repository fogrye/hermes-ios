import UIKit

/// One column of full-width, self-sizing items (`TranscriptMetrics` holds their heights).
///
/// Why not `UICollectionViewCompositionalLayout`: this layout owns the one thing a chat needs from it and a stock layout
/// does not promise. A row's height is measured when its cell is first shown; until then the item has a provisional height
/// that never moves by itself. When a measurement moves content, the layout says which way the view has to move so that
/// *what the reader sees stays put*: a row measured above the visible top pushes the offset by its change. Everything else
/// that moves the view (following the end, landing a sent message) is the controller's, from explicit offsets; nothing
/// scrolls programmatically to chase an estimate.
///
/// A transcript shorter than the viewport sits at the bottom of it (the content starts lower by the free space).
@MainActor
final class TranscriptLayout: UICollectionViewLayout {
    private(set) var metrics: TranscriptMetrics
    /// Free space above a short transcript; 0 once it fills the viewport.
    private(set) var leading: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0
    private var width: CGFloat = 0
    private var viewport: CGFloat = 0
    private var attributes: [Int: UICollectionViewLayoutAttributes] = [:]
    /// Items set by the controller, adopted by the next `prepare()`: UIKit asks for the attributes of the *old* items
    /// while it applies a batch of updates, so the layout must not swap them before it has been told to prepare.
    private var pendingIDs: [String]?

    init(topPadding: CGFloat, bottomPadding: CGFloat, pixel: CGFloat) {
        metrics = TranscriptMetrics(topPadding: topPadding, bottomPadding: bottomPadding, pixel: pixel)
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Items

    /// Sets the items in order. Call it right before the data source applies the same ids.
    func setIDs(_ ids: [String]) {
        pendingIDs = ids == metrics.ids ? nil : ids
    }

    /// Takes the items set by `setIDs` now (before the first layout pass, which has nothing to keep consistent).
    func adoptPendingIDs() {
        guard let ids = pendingIDs else { return }
        pendingIDs = nil
        metrics.replaceIDs(ids)
        attributes.removeAll(keepingCapacity: true)
    }

    /// Every measurement is stale (the width or the type size changed).
    func resetMeasurements() {
        metrics.resetMeasurements()
        attributes.removeAll(keepingCapacity: true)
        invalidateLayout()
    }

    /// The frame of the item in content coordinates, as laid out now.
    func frame(of id: String) -> CGRect? {
        guard let index = metrics.index(of: id) else { return nil }
        return CGRect(x: 0, y: leading + metrics.top(at: index), width: width, height: metrics.height(at: index))
    }

    func isMeasured(_ id: String) -> Bool { metrics.isMeasured(id) }

    /// The index of the first item that reaches below content y `visibleTop`: what a reader sees first.
    func firstIndex(reaching visibleTop: CGFloat) -> Int? {
        let range = metrics.indices(from: visibleTop - leading, to: visibleTop - leading)
        return range.first
    }

    /// The content height for a viewport of `height` (the visible area between the insets), from the items as set. What the
    /// first layout pass will report; the controller uses it to start at the end before any cell exists.
    func contentHeight(forViewport height: CGFloat) -> CGFloat {
        max(height, metrics.total)
    }

    // MARK: Layout

    override var collectionViewContentSize: CGSize {
        CGSize(width: width, height: contentHeight)
    }

    override func prepare() {
        super.prepare()
        guard let view = collectionView else { return }
        adoptPendingIDs()
        let inset = view.adjustedContentInset
        let newWidth = view.bounds.width - inset.left - inset.right
        if width > 0, abs(newWidth - width) > 0.5 { metrics.resetMeasurements() }
        width = newWidth
        viewport = max(0, view.bounds.height - inset.top - inset.bottom)
        leading = max(0, viewport - metrics.total)
        contentHeight = leading + metrics.total
        attributes.removeAll(keepingCapacity: true)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard width > 0 else { return [] }
        let range = metrics.indices(from: rect.minY - leading, to: rect.maxY - leading)
        return range.map { layoutAttributes(at: $0) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.item < metrics.count else { return nil }
        return layoutAttributes(at: indexPath.item)
    }

    private func layoutAttributes(at index: Int) -> UICollectionViewLayoutAttributes {
        if let cached = attributes[index] { return cached }
        let made = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        made.frame = CGRect(x: 0, y: leading + metrics.top(at: index), width: width, height: metrics.height(at: index))
        attributes[index] = made
        return made
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let view = collectionView else { return false }
        return newBounds.size != view.bounds.size
    }

    override func shouldInvalidateLayout(
        forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
        withOriginalAttributes original: UICollectionViewLayoutAttributes
    ) -> Bool {
        abs(preferred.size.height - original.size.height) >= 0.5
    }

    override func invalidationContext(
        forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
        withOriginalAttributes original: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        let item = preferred.indexPath.item
        guard width > 0, let view = collectionView, item < metrics.count else { return context }
        let top = leading + metrics.top(at: item)
        let id = metrics.ids[item]
        let scrollable = contentHeight > viewport
        let wasMeasured = metrics.isMeasured(id)
        let delta = metrics.setMeasured(preferred.size.height, for: id)
        guard delta != 0 else { return context }
        attributes.removeAll(keepingCapacity: true)
        if scrollable {
            let visibleTop = view.contentOffset.y + view.adjustedContentInset.top
            // A row measured for the first time that starts above what the reader sees moves everything below it: the view
            // moves by as much. A row that changed after being measured (a streamed block, a disclosure) only does when it
            // lies wholly above: its growth is at its end, below the line the reader is on.
            let above = wasMeasured ? top + original.size.height <= visibleTop : top < visibleTop
            if above { context.contentOffsetAdjustment = CGPoint(x: 0, y: delta) }
            context.contentSizeAdjustment = CGSize(width: 0, height: delta)
        }
        return context
    }

    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        proposedContentOffset
    }

    /// A row that leaves (an answered request card) fades out where it was; the default is to vanish at once.
    override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let attributes = layoutAttributesForItem(at: itemIndexPath)?.copy() as? UICollectionViewLayoutAttributes
        else { return nil }
        attributes.alpha = 0
        return attributes
    }
}
