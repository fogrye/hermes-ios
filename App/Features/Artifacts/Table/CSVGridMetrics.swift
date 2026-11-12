import HermesCore
import UIKit

/// How a cell's text is shown: one line, line breaks as a symbol, and no more than a screenful of a very long value (the whole
/// value is one tap or long press away).
enum CSVCellText {
    /// The most characters of a value that are drawn or measured.
    static let limit = 300

    static func display(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        let head = value.prefix(limit)
        // A cell that has no line break or tab (nearly every cell) is shown as it is, with no copy.
        guard head.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) else {
            return head.count == value.count ? value : String(head)
        }
        var text = ""
        for character in head {
            if character.isNewline {
                text += "\u{21B5}"
            } else if character == "\t" {
                text += " "
            } else {
                text.append(character)
            }
        }
        return text
    }
}

/// The type, padding and colors of the grid for one trait collection. Everything scales with Dynamic Type.
struct CSVGridStyle {
    let bodyFont: UIFont
    let headerFont: UIFont
    let horizontalPadding: CGFloat
    let rowHeight: CGFloat
    let minColumnWidth: CGFloat
    let maxColumnWidth: CGFloat
    /// The hairline between cells and under the header, one device pixel.
    let hairline: CGFloat

    init(traits: UITraitCollection) {
        let metrics = UIFontMetrics(forTextStyle: .subheadline)
        // Scaled for the trait collection given, which may come from a view that is not in a window yet.
        let scaled = metrics.scaledValue(for: 15, compatibleWith: traits)
        bodyFont = UIFont.monospacedDigitSystemFont(ofSize: scaled, weight: .regular)
        headerFont = UIFont.monospacedDigitSystemFont(ofSize: scaled, weight: .semibold)
        horizontalPadding = metrics.scaledValue(for: 10, compatibleWith: traits)
        rowHeight = ceil(bodyFont.lineHeight + 2 * metrics.scaledValue(for: 8, compatibleWith: traits))
        minColumnWidth = metrics.scaledValue(for: 56, compatibleWith: traits)
        maxColumnWidth = metrics.scaledValue(for: 260, compatibleWith: traits)
        hairline = 1 / max(traits.displayScale, 1)
    }

    // MARK: Colors (all opaque: the pinned row and column hide what scrolls under them)

    static let bodyBackground = UIColor.systemBackground
    static let stripeBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.085, alpha: 1) : UIColor(white: 0.965, alpha: 1)
    }
    static let headerBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.17, alpha: 1) : UIColor(white: 0.925, alpha: 1)
    }
    static let highlight = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.26, alpha: 1) : UIColor(white: 0.85, alpha: 1)
    }
}

/// Where every column and row of a table goes for one width and type size. Measured from the cells that make a column wide
/// (`DelimitedTable.Column.widest`), so a 100 000-row table costs a few hundred measurements, and a width never changes
/// once the grid is on screen except when the type size or the window does.
struct CSVGridMetrics {
    let columnWidths: [CGFloat]
    /// Left edge of every column, and the right edge of the last: `columnWidths.count + 1` values.
    let columnX: [CGFloat]
    let rowHeight: CGFloat
    /// The first column stays under the left edge while the rest scrolls.
    let pinsFirstColumn: Bool

    static let empty = Self(columnWidths: [], columnX: [0], rowHeight: 1, pinsFirstColumn: false)

    var contentWidth: CGFloat { columnX[columnX.count - 1] }

    /// - Parameters:
    ///   - availableWidth: the width the grid is laid out in; a table narrower than it is spread over it.
    ///   - pinsFirstColumn: the wish; a first column wider than most of the screen is never pinned.
    init(table: DelimitedTable, style: CSVGridStyle, availableWidth: CGFloat, pinsFirstColumn wantsPin: Bool) {
        rowHeight = style.rowHeight
        let cap = max(style.minColumnWidth, min(style.maxColumnWidth, availableWidth * 0.8))
        var widths: [CGFloat] = []
        widths.reserveCapacity(table.columnCount)
        for column in 0..<table.columnCount {
            var text = Self.width(of: table.value(record: 0, column: column), font: style.headerFont)
            for value in table.columns[column].widest { text = max(text, Self.width(of: value, font: style.bodyFont)) }
            widths.append(min(cap, max(style.minColumnWidth, ceil(text) + 2 * style.horizontalPadding)))
        }
        // A short table fills the width instead of huddling on the left.
        let total = widths.reduce(0, +)
        if !widths.isEmpty, total < availableWidth {
            let extra = (availableWidth - total) / CGFloat(widths.count)
            widths = widths.map { floor($0 + extra) }
        }
        var edges: [CGFloat] = [0]
        edges.reserveCapacity(widths.count + 1)
        for width in widths { edges.append(edges[edges.count - 1] + width) }
        columnWidths = widths
        columnX = edges
        pinsFirstColumn = wantsPin && widths.count > 1 && (widths.first ?? 0) <= availableWidth * 0.6
    }

    private init(columnWidths: [CGFloat], columnX: [CGFloat], rowHeight: CGFloat, pinsFirstColumn: Bool) {
        self.columnWidths = columnWidths
        self.columnX = columnX
        self.rowHeight = rowHeight
        self.pinsFirstColumn = pinsFirstColumn
    }

    private static func width(of value: String, font: UIFont) -> CGFloat {
        (CSVCellText.display(value) as NSString).size(withAttributes: [.font: font]).width
    }

    /// The columns whose span meets `minX..<maxX`.
    func columns(from minX: CGFloat, to maxX: CGFloat) -> ClosedRange<Int>? {
        let count = columnWidths.count
        guard count > 0, maxX > minX else { return nil }
        // First column whose right edge is past `minX`.
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if columnX[middle + 1] > minX { high = middle } else { low = middle + 1 }
        }
        guard low < count else { return nil }
        var last = low
        while last + 1 < count, columnX[last + 1] < maxX { last += 1 }
        return low...last
    }
}
