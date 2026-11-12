import UIKit

/// A grid of cells for a collection view: item `row * columnCount + column`, row 0 the header. Cells are placed from the
/// column edges and the row height alone, so nothing is stored per cell and a table of millions of cells costs what the
/// handful on screen cost. The header row stays under the top edge and, when `pinsFirstColumn`, the first column under the
/// leading edge, the way a spreadsheet freezes panes (the frames of those cells follow the scroll offset; z order puts the
/// corner over the header and the first column, and those over the body).
final class CSVGridLayout: UICollectionViewLayout {
    private(set) var metrics = CSVGridMetrics.empty
    private(set) var rowCount = 0
    private(set) var columnCount = 0

    /// Pinned: z order of the header row, the first column and their corner over the body.
    private static let cornerZ = 3
    private static let headerZ = 2
    private static let columnZ = 1

    func configure(metrics: CSVGridMetrics, rowCount: Int, columnCount: Int) {
        self.metrics = metrics
        self.rowCount = rowCount
        self.columnCount = columnCount
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: metrics.contentWidth, height: CGFloat(rowCount) * metrics.rowHeight)
    }

    /// The pinned cells move with every scroll tick, so every one asks again.
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard rowCount > 0, columnCount > 0, collectionView != nil else { return [] }
        let height = metrics.rowHeight
        let firstRow = max(0, Int((rect.minY / height).rounded(.down)))
        let lastRow = min(rowCount - 1, Int((rect.maxY / height).rounded(.up)) - 1)
        var rows: [Int] = []
        if firstRow <= lastRow { rows = Array(firstRow...lastRow) }
        // The header row is always on screen.
        if firstRow > 0 { rows.insert(0, at: 0) }
        var columns: [Int] = []
        if let visible = metrics.columns(from: rect.minX, to: rect.maxX) { columns = Array(visible) }
        if metrics.pinsFirstColumn, columns.first != 0 { columns.insert(0, at: 0) }
        var result: [UICollectionViewLayoutAttributes] = []
        result.reserveCapacity(rows.count * columns.count)
        for row in rows {
            for column in columns { result.append(attributes(row: row, column: column)) }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard columnCount > 0, indexPath.item < rowCount * columnCount else { return nil }
        return attributes(row: indexPath.item / columnCount, column: indexPath.item % columnCount)
    }

    private func attributes(row: Int, column: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: row * columnCount + column, section: 0))
        var frame = CGRect(
            x: metrics.columnX[column], y: CGFloat(row) * metrics.rowHeight,
            width: metrics.columnWidths[column], height: metrics.rowHeight
        )
        let offset = collectionView?.contentOffset ?? .zero
        let inset = collectionView?.adjustedContentInset ?? .zero
        let isPinnedColumn = column == 0 && metrics.pinsFirstColumn
        if row == 0 { frame.origin.y = max(frame.origin.y, offset.y + inset.top) }
        if isPinnedColumn { frame.origin.x = max(frame.origin.x, offset.x + inset.left) }
        attributes.frame = frame
        attributes.zIndex = row == 0 ? (isPinnedColumn ? Self.cornerZ : Self.headerZ) : (isPinnedColumn ? Self.columnZ : 0)
        return attributes
    }

    func indexPath(row: Int, column: Int) -> IndexPath { IndexPath(item: row * columnCount + column, section: 0) }
}
