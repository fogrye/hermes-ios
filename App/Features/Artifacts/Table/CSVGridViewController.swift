import HermesCore
import SwiftUI
import UIKit

/// One cell of a table, named by its record (0 is the header) and column.
struct CSVCellReference: Identifiable, Hashable {
    let record: Int
    let column: Int

    var id: String { "\(record):\(column)" }
}

/// A label and two hairlines: the whole cell. Frames are set by hand (no Auto Layout in a cell that is placed hundreds of times
/// per scroll tick).
final class CSVGridCell: UICollectionViewCell {
    private let label = UILabel()
    private let trailingRule = UIView()
    private let bottomRule = UIView()
    private var horizontalPadding: CGFloat = 10
    private var hairline: CGFloat = 1
    private var restingBackground = UIColor.systemBackground

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.textAlignment = .natural
        // Nothing in a table is laid out right to left: columns run in the order of the file.
        semanticContentAttribute = .forceLeftToRight
        contentView.addSubview(label)
        trailingRule.backgroundColor = .separator
        bottomRule.backgroundColor = .separator
        contentView.addSubview(trailingRule)
        contentView.addSubview(bottomRule)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    struct Content {
        var text: String
        var font: UIFont
        var alignment: NSTextAlignment
        var background: UIColor
        var isHeader: Bool
        var isPinnedColumn: Bool
        var accessibilityText: String
        var style: CSVGridStyle
    }

    func configure(_ content: Content) {
        label.text = content.text
        label.font = content.font
        label.textAlignment = content.alignment
        label.textColor = .label
        restingBackground = content.background
        horizontalPadding = content.style.horizontalPadding
        hairline = content.style.hairline
        bottomRule.isHidden = !content.isHeader
        bottomRule.backgroundColor = .opaqueSeparator
        // The pinned column's edge is the one that matters while the rest scrolls under it.
        trailingRule.backgroundColor = content.isPinnedColumn ? .opaqueSeparator : .separator
        accessibilityLabel = content.accessibilityText
        accessibilityTraits = content.isHeader ? .header : .none
        updateBackground()
        setNeedsLayout()
    }

    override var isHighlighted: Bool { didSet { updateBackground() } }

    private func updateBackground() {
        contentView.backgroundColor = isHighlighted ? CSVGridStyle.highlight : restingBackground
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        label.frame = CGRect(
            x: horizontalPadding, y: 0, width: max(0, bounds.width - 2 * horizontalPadding), height: bounds.height
        )
        trailingRule.frame = CGRect(x: bounds.width - hairline, y: 0, width: hairline, height: bounds.height)
        bottomRule.frame = CGRect(x: 0, y: bounds.height - hairline, width: bounds.width, height: hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        label.text = nil
    }
}

/// A table on screen: a collection view over `CSVGridLayout`. Cells are made on demand from the table (a 100 000-row file
/// never has more cells than fit the screen), the geometry is measured once when the width is known, and a change of type
/// size measures again.
final class CSVGridViewController: UIViewController {
    private let table: DelimitedTable
    private let layout = CSVGridLayout()
    private var collectionView: UICollectionView!
    private var style: CSVGridStyle
    private var laidOutWidth: CGFloat = 0
    private var cellRegistration: UICollectionView.CellRegistration<CSVGridCell, Int>!

    /// The first column is wanted pinned.
    var pinsFirstColumn: Bool {
        didSet {
            guard pinsFirstColumn != oldValue, laidOutWidth > 0 else { return }
            remeasure()
        }
    }

    /// Called with a cell that was tapped or asked for in a context menu.
    var onSelect: (CSVCellReference) -> Void = { _ in }

    init(table: DelimitedTable, pinsFirstColumn: Bool) {
        self.table = table
        self.pinsFirstColumn = pinsFirstColumn
        style = CSVGridStyle(traits: .current)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Life cycle

    override func loadView() {
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .systemBackground
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.contentInsetAdjustmentBehavior = .always
        collectionView.showsVerticalScrollIndicator = true
        collectionView.showsHorizontalScrollIndicator = true
        collectionView.alwaysBounceVertical = true
        collectionView.semanticContentAttribute = .forceLeftToRight
        collectionView.accessibilityIdentifier = "artifacts.detail.table"
        collectionView.isAccessibilityElement = false
        view = collectionView
        cellRegistration = UICollectionView.CellRegistration<CSVGridCell, Int> { [weak self] cell, _, item in
            guard let self else { return }
            cell.configure(self.content(forItem: item))
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.remeasure()
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = collectionView.bounds.width - collectionView.adjustedContentInset.left - collectionView.adjustedContentInset.right
        guard width > 0, width != laidOutWidth else { return }
        laidOutWidth = width
        remeasure()
    }

    private func remeasure() {
        style = CSVGridStyle(traits: traitCollection)
        let metrics = CSVGridMetrics(
            table: table, style: style, availableWidth: laidOutWidth, pinsFirstColumn: pinsFirstColumn
        )
        layout.configure(metrics: metrics, rowCount: table.recordCount, columnCount: table.columnCount)
        collectionView.reloadData()
    }

    // MARK: Content

    private func content(forItem item: Int) -> CSVGridCell.Content {
        let columns = max(table.columnCount, 1)
        let record = item / columns
        let column = item % columns
        let value = table.value(record: record, column: column)
        let isHeader = record == 0
        let isNumeric = table.columns[column].isNumeric
        let pinned = column == 0 && layout.metrics.pinsFirstColumn
        let background: UIColor = if isHeader {
            CSVGridStyle.headerBackground
        } else {
            record.isMultiple(of: 2) ? CSVGridStyle.stripeBackground : CSVGridStyle.bodyBackground
        }
        let header = table.value(record: 0, column: column)
        return CSVGridCell.Content(
            text: CSVCellText.display(value),
            font: isHeader ? style.headerFont : style.bodyFont,
            alignment: isNumeric ? .right : .left,
            background: background,
            isHeader: isHeader,
            isPinnedColumn: pinned,
            accessibilityText: isHeader || header.isEmpty ? value : "\(header): \(value)",
            style: style
        )
    }

    private func reference(for indexPath: IndexPath) -> CSVCellReference {
        let columns = max(table.columnCount, 1)
        return CSVCellReference(record: indexPath.item / columns, column: indexPath.item % columns)
    }
}

extension CSVGridViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        table.recordCount * table.columnCount
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        onSelect(reference(for: indexPath))
    }

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let cell = reference(for: indexPath)
        let table = table
        let select = onSelect
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: "Show Full Value", image: UIImage(systemName: "text.magnifyingglass")) { _ in select(cell) },
                UIAction(title: "Copy Value", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = table.value(record: cell.record, column: cell.column)
                },
                UIAction(title: "Copy Row", image: UIImage(systemName: "rectangle.split.3x1")) { _ in
                    UIPasteboard.general.string = table.values(ofRecord: cell.record).joined(separator: "\t")
                },
            ])
        }
    }
}

/// The grid in SwiftUI. The table never changes for the life of the view (a new table is a new view: `.id` it).
struct CSVGridView: UIViewControllerRepresentable {
    let table: DelimitedTable
    let pinsFirstColumn: Bool
    @Binding var selection: CSVCellReference?

    func makeUIViewController(context: Context) -> CSVGridViewController {
        let controller = CSVGridViewController(table: table, pinsFirstColumn: pinsFirstColumn)
        controller.onSelect = { [binding = $selection] in binding.wrappedValue = $0 }
        return controller
    }

    func updateUIViewController(_ controller: CSVGridViewController, context: Context) {
        controller.pinsFirstColumn = pinsFirstColumn
    }
}
