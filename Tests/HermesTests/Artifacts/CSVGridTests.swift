import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The table behind the Artifact viewer's CSV and TSV pages: column widths from content, the pinned header row and first
/// column, how little is built for a table of 50 000 rows, and that the controller is freed with its screen.
@MainActor
@Suite("CSV grid", .serialized)
struct CSVGridTests {
    private func table(rows: Int, columns: Int = 6) -> DelimitedTable {
        var text = (0..<columns).map { "column \($0)" }.joined(separator: ",") + "\n"
        for row in 1...max(rows, 1) {
            text += (0..<columns).map { column in column == 0 ? "\(row)" : "cell \(row) \(column)" }.joined(separator: ",") + "\n"
        }
        return DelimitedText.parse(text)
    }

    private func window(hosting controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 700)
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    // MARK: Metrics

    @Test("columns are as wide as their widest cell, capped, and a short table fills the width")
    func widths() {
        let style = CSVGridStyle(traits: UITraitCollection(preferredContentSizeCategory: .large))
        let table = DelimitedText.parse("a,description\n1,\(String(repeating: "word ", count: 80))\n22,short\n")
        let narrow = CSVGridMetrics(table: table, style: style, availableWidth: 200, pinsFirstColumn: true)
        #expect(narrow.columnWidths.count == 2)
        #expect(narrow.columnWidths[0] >= style.minColumnWidth)
        #expect(narrow.columnWidths[1] <= max(style.minColumnWidth, min(style.maxColumnWidth, 200 * 0.8)) + 0.5, "capped")
        let short = DelimitedText.parse("a,b\n1,2\n")
        let wide = CSVGridMetrics(table: short, style: style, availableWidth: 400, pinsFirstColumn: true)
        #expect(wide.contentWidth >= 399, "spread over the width")
        #expect(wide.columnX.count == 3)
        #expect(zip(wide.columnX, wide.columnX.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test("a bigger type size makes rows taller and columns wider")
    func typeSize() {
        let table = table(rows: 3)
        let small = CSVGridStyle(traits: UITraitCollection(preferredContentSizeCategory: .small))
        let large = CSVGridStyle(traits: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraLarge))
        #expect(large.rowHeight > small.rowHeight)
        let narrow = CSVGridMetrics(table: table, style: small, availableWidth: 100, pinsFirstColumn: false)
        let wide = CSVGridMetrics(table: table, style: large, availableWidth: 100, pinsFirstColumn: false)
        #expect(wide.contentWidth > narrow.contentWidth)
    }

    @Test("a first column that fills most of the screen is not pinned, nor is a one-column table")
    func pinning() {
        let style = CSVGridStyle(traits: UITraitCollection(preferredContentSizeCategory: .large))
        let two = DelimitedText.parse("name,x\n\(String(repeating: "w", count: 60)),1\n")
        #expect(!CSVGridMetrics(table: two, style: style, availableWidth: 300, pinsFirstColumn: true).pinsFirstColumn)
        let one = DelimitedText.parse("name\nAda\n")
        #expect(!CSVGridMetrics(table: one, style: style, availableWidth: 300, pinsFirstColumn: true).pinsFirstColumn)
        let fine = DelimitedText.parse("id,x\n1,2\n")
        #expect(CSVGridMetrics(table: fine, style: style, availableWidth: 300, pinsFirstColumn: true).pinsFirstColumn)
        #expect(!CSVGridMetrics(table: fine, style: style, availableWidth: 300, pinsFirstColumn: false).pinsFirstColumn)
    }

    @Test("a line break shows as a symbol and a very long value is cut for drawing")
    func displayText() {
        #expect(CSVCellText.display("a\nb") == "a\u{21B5}b")
        #expect(CSVCellText.display("a\r\nb") == "a\u{21B5}b")
        #expect(CSVCellText.display("plain") == "plain")
        #expect(CSVCellText.display(String(repeating: "x", count: 1_000)).count == CSVCellText.limit)
    }

    // MARK: Layout

    @Test("the header row and the first column follow the scroll offset, the rest scrolls")
    func pinnedCells() throws {
        let table = table(rows: 5_000, columns: 12)
        let controller = CSVGridViewController(table: table, pinsFirstColumn: true)
        let window = try window(hosting: controller)
        defer { window.isHidden = true }
        let collection = try #require(controller.view as? UICollectionView)
        collection.layoutIfNeeded()
        let layout = try #require(collection.collectionViewLayout as? CSVGridLayout)
        #expect(layout.rowCount == table.recordCount)
        #expect(layout.columnCount == 12)
        #expect(collection.contentSize.height == CGFloat(table.recordCount) * layout.metrics.rowHeight)
        #expect(layout.metrics.pinsFirstColumn)

        collection.contentOffset = CGPoint(x: 300, y: 4_000)
        collection.layoutIfNeeded()
        let corner = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        let header = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 5, section: 0)))
        let firstColumn = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 12 * 400, section: 0)))
        let body = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 12 * 400 + 3, section: 0)))
        let top = collection.contentOffset.y + collection.adjustedContentInset.top
        let leading = collection.contentOffset.x + collection.adjustedContentInset.left
        #expect(corner.frame.minY == top)
        #expect(corner.frame.minX == leading)
        #expect(header.frame.minY == top)
        #expect(header.frame.minX == layout.metrics.columnX[5], "the header scrolls sideways with the table")
        #expect(firstColumn.frame.minX == leading)
        #expect(firstColumn.frame.minY == 400 * layout.metrics.rowHeight, "the first column scrolls vertically")
        #expect(body.frame.minX == layout.metrics.columnX[3])
        #expect(corner.zIndex > header.zIndex && header.zIndex > firstColumn.zIndex && firstColumn.zIndex > body.zIndex)

        // At the start nothing has moved: the corner sits where the table starts, below whatever the safe area takes.
        collection.contentOffset = CGPoint(x: 0, y: -collection.adjustedContentInset.top)
        collection.layoutIfNeeded()
        let restingCorner = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        #expect(restingCorner.frame.origin == .zero)
    }

    @Test("only the cells on screen are made, whatever the size of the table")
    func visibleCellsOnly() throws {
        let table = table(rows: 50_000, columns: 8)
        let controller = CSVGridViewController(table: table, pinsFirstColumn: true)
        let window = try window(hosting: controller)
        defer { window.isHidden = true }
        let collection = try #require(controller.view as? UICollectionView)
        collection.layoutIfNeeded()
        #expect(!collection.visibleCells.isEmpty)
        #expect(collection.visibleCells.count < 200)
        collection.contentOffset = CGPoint(x: 0, y: 1_000_000)
        collection.layoutIfNeeded()
        #expect(collection.visibleCells.count < 200)
        let last = collection.contentSize.height - collection.bounds.height
        collection.contentOffset = CGPoint(x: 0, y: last)
        collection.layoutIfNeeded()
        #expect(collection.visibleCells.count < 200)
    }

    @Test("scrolling a 50 000-row table costs a few milliseconds a step")
    func scrollingCost() throws {
        let table = table(rows: 50_000, columns: 8)
        let controller = CSVGridViewController(table: table, pinsFirstColumn: true)
        let window = try window(hosting: controller)
        defer { window.isHidden = true }
        let collection = try #require(controller.view as? UICollectionView)
        collection.layoutIfNeeded()
        let steps = 300
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for step in 0..<steps {
                collection.contentOffset = CGPoint(x: CGFloat(step % 40) * 7, y: CGFloat(step) * 23)
                collection.layoutIfNeeded()
            }
        }
        let perStep = elapsed / steps
        print("CSV grid: \(perStep) per scroll step over \(steps) steps")
        // A frame is 8 ms at 120 Hz; a debug build on a loaded simulator gets a wide margin.
        #expect(perStep < .milliseconds(40), "\(perStep)")
    }

    @Test("the controller and its table are freed with the screen")
    func freed() async throws {
        weak var weakController: CSVGridViewController?
        let window: UIWindow
        do {
            let controller = CSVGridViewController(table: table(rows: 100), pinsFirstColumn: true)
            weakController = controller
            window = try self.window(hosting: controller)
            window.layoutIfNeeded()
        }
        window.rootViewController = nil
        window.isHidden = true
        #expect(await eventually { weakController == nil })
    }
}
