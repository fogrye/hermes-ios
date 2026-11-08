import HermesMarkdown
import SwiftUI

/// Pipe table in a horizontal scroll view: header emphasis, grid lines, per-column alignment.
struct MarkdownTableView: View, Equatable {
    let table: MarkdownTable
    let style: MarkdownStyle

    @Environment(\.markdownFiles) private var files

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.table == rhs.table && lhs.style == rhs.style
    }

    private var columnCount: Int { max(table.header.count, 1) }
    private var rowCount: Int { table.rows.count + 1 }

    var body: some View {
        FadingHorizontalScroll { grid }
    }

    /// The table itself (sized to its content); `body` only adds horizontal scrolling.
    var grid: some View {
        TableGridLayout(columns: columnCount, maxColumnWidth: 280) {
            ForEach(0..<columnCount, id: \.self) { column in
                cell(column < table.header.count ? table.header[column] : "", column: column, row: 0)
            }
            ForEach(table.rows.indices, id: \.self) { rowIndex in
                ForEach(0..<columnCount, id: \.self) { column in
                    let row = table.rows[rowIndex]
                    cell(column < row.count ? row[column] : "", column: column, row: rowIndex + 1)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Self.lineColor, lineWidth: 0.5)
        }
    }

    static var lineColor: Color { Color.primary.opacity(0.18) }

    private func alignment(for column: Int) -> Alignment {
        guard column < table.alignments.count else { return .topLeading }
        switch table.alignments[column] {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }

    private func textAlignment(for column: Int) -> TextAlignment {
        guard column < table.alignments.count else { return .leading }
        switch table.alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func cell(_ text: String, column: Int, row: Int) -> some View {
        let isHeader = row == 0
        let isLastColumn = column == columnCount - 1
        let isLastRow = row == rowCount - 1
        let attributed = InlineRenderer.render(text, codeFont: style.codeFont, files: files)
        return InlineContent(attributed: attributed, textStyle: style.bodyTextStyle)
            .fontWeight(isHeader ? .semibold : nil)
            .multilineTextAlignment(textAlignment(for: column))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(for: column))
            .background(isHeader ? Color.primary.opacity(0.07) : Color.clear)
            .overlay(alignment: .trailing) {
                if !isLastColumn { Rectangle().fill(Self.lineColor).frame(width: 0.5) }
            }
            .overlay(alignment: .bottom) {
                if !isLastRow { Rectangle().fill(Self.lineColor).frame(height: 0.5) }
            }
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }
}

/// Lays cells out row-major in `columns` columns. Column width = widest cell (capped, so long
/// text wraps instead of stretching the table); row height = tallest wrapped cell.
struct TableGridLayout: Layout {
    let columns: Int
    let maxColumnWidth: CGFloat

    struct Cache {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func measure(_ subviews: Subviews, _ cache: inout Cache) {
        guard cache.widths.isEmpty, columns > 0, !subviews.isEmpty else { return }
        let rows = (subviews.count + columns - 1) / columns
        var widths = [CGFloat](repeating: 0, count: columns)
        for (index, subview) in subviews.enumerated() {
            let ideal = subview.sizeThatFits(.unspecified).width
            widths[index % columns] = max(widths[index % columns], min(ideal, maxColumnWidth))
        }
        var heights = [CGFloat](repeating: 0, count: rows)
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil))
            heights[index / columns] = max(heights[index / columns], size.height)
        }
        cache.widths = widths
        cache.heights = heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        measure(subviews, &cache)
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(subviews, &cache)
        guard !cache.widths.isEmpty else { return }
        var y = bounds.minY
        for row in 0..<cache.heights.count {
            var x = bounds.minX
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: cache.widths[column], height: cache.heights[row])
                )
                x += cache.widths[column]
            }
            y += cache.heights[row]
        }
    }
}
