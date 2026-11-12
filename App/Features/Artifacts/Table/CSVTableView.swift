import HermesCore
import SwiftUI

/// Where a table's text was cut short by the host (it hands out the first 512 KiB of a file it will not stream whole).
struct CSVTableCut: Equatable {
    var shown: Int64
    var total: Int64
}

/// A CSV or TSV as a table: how many rows and columns on top, the grid (header row and first column pinned, both axes
/// scrolling) under it, and under that, only when something was left out, a note that says what and how to get the rest.
/// Tap a cell, or long-press for the menu, for its full value.
struct CSVTableView: View {
    let table: DelimitedTable
    var cut: CSVTableCut?
    /// Hands out the file whole (the way to the rest of a table that was cut).
    var share: (() -> Void)?

    @AppStorage(CSVTablePreferences.pinsFirstColumnKey) private var pinsFirstColumn = true
    @State private var selection: CSVCellReference?

    private var note: String? {
        var parts: [String] = []
        if table.isRowLimited {
            parts.append("Showing the first \(table.rowCount.formatted()) rows.")
        }
        if table.isColumnLimited {
            parts.append("Showing the first \(table.columnCount.formatted()) columns.")
        }
        if let cut {
            let shown = ByteCountFormatter.string(fromByteCount: cut.shown, countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: cut.total, countStyle: .file)
            parts.append("Showing the first \(shown) of \(total).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ") + " Share the file to read the rest."
    }

    var body: some View {
        if table.recordCount == 0 {
            ContentUnavailableView("Empty Table", systemImage: "tablecells", description: Text("This file has no rows."))
                .accessibilityIdentifier("artifacts.detail.table.empty")
        } else {
            let note = note
            VStack(spacing: 0) {
                summary
                CSVGridView(table: table, pinsFirstColumn: pinsFirstColumn, selection: $selection)
                    // Without a note the rows scroll under the home indicator; with one, they stop at the bar.
                    .ignoresSafeArea(.container, edges: note == nil ? .bottom : [])
                if let note {
                    CSVTableNote(text: note, share: share)
                }
            }
            .sheet(item: $selection) { cell in
                CSVCellSheet(table: table, cell: cell)
            }
        }
    }

    /// "50,000 rows · 8 columns": one line of a fixed height, there from the first frame.
    private var summary: some View {
        let rows = table.rowCount == 1 ? "1 row" : "\(table.rowCount.formatted()) rows"
        let columns = table.columnCount == 1 ? "1 column" : "\(table.columnCount.formatted()) columns"
        let prefix = table.isRowLimited || cut != nil ? "First " : ""
        return Text("\(prefix)\(rows) \u{00B7} \(columns)")
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.s)
            .accessibilityIdentifier("artifacts.detail.table.summary")
    }
}

enum CSVTablePreferences {
    static let pinsFirstColumnKey = "artifacts.table.pinsFirstColumn"
}

private struct CSVTableNote: View {
    let text: String
    let share: (() -> Void)?

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "scissors")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: Theme.Spacing.s)
            if let share {
                Button("Share", action: share)
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("artifacts.detail.table.share")
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("artifacts.detail.table.note")
    }
}

/// One cell's whole value, selectable, with its column and row.
private struct CSVCellSheet: View {
    let table: DelimitedTable
    let cell: CSVCellReference

    @Environment(\.dismiss) private var dismiss

    /// A value of megabytes is cut for display (Copy still copies all of it).
    private static let displayLimit = 20_000

    private var value: String { table.value(record: cell.record, column: cell.column) }

    private var columnName: String {
        let header = table.value(record: 0, column: cell.column)
        return header.isEmpty ? "Column \(cell.column + 1)" : header
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text(value.isEmpty ? "Empty" : String(value.prefix(Self.displayLimit)))
                        .font(.body.monospacedDigit())
                        .foregroundStyle(value.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if value.count > Self.displayLimit {
                        Text("Showing the first \(Self.displayLimit.formatted()) characters of \(value.count.formatted()).")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(Theme.Spacing.l)
            }
            .navigationTitle(columnName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = value }
                        .accessibilityIdentifier("artifacts.detail.table.cell.copy")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Text(cell.record == 0 ? "Header" : "Row \(cell.record.formatted())")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Theme.Spacing.s)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("artifacts.detail.table.cell")
    }
}
