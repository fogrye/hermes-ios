import SwiftUI
import UniformTypeIdentifiers

/// The stored reports as one zip, handed to the share sheet. The archive is built when the sheet asks for the file (the
/// reader picked a destination), not when Settings draws, so an unused row costs nothing.
nonisolated struct DiagnosticsArchive: Transferable {
    let store: DiagnosticsStore

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .zip) { archive in
            let file = try await archive.store.makeArchive()
            return SentTransferredFile(file)
        }
    }
}

/// Settings > Diagnostics: how many MetricKit reports this iPhone holds, with Share and Delete in a menu. Nothing leaves
/// the device unless the reader shares it. The row is there from the first frame; the count is a placeholder of the same
/// size until it is read.
struct DiagnosticsSettingsGroup: View {
    var model: SettingsViewModel
    @State private var isConfirmingDelete = false

    var body: some View {
        if let store = model.diagnostics {
            GraphiteGroup(
                title: "Diagnostics",
                footer: "Crash, hang, performance and failed-attachment reports stay on this iPhone. Share them to help fix a problem."
            ) {
                Menu {
                    ShareLink(
                        item: DiagnosticsArchive(store: store),
                        preview: SharePreview("Hermes Diagnostics", image: Image(systemName: "doc.zipper"))
                    ) {
                        Label("Share Reports", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("settings.diagnostics.share")
                    Button("Delete Reports", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                        .accessibilityIdentifier("settings.diagnostics.delete")
                } label: {
                    GraphiteRow(title: "Reports") {
                        if let count = model.diagnosticsCount {
                            GraphiteValue(text: Self.countText(count), mono: true)
                        } else {
                            GraphiteValue(text: Self.countText(0), mono: true).redacted(reason: .placeholder)
                        }
                        GraphiteChevron()
                    }
                }
                .buttonStyle(.plain)
                .disabled((model.diagnosticsCount ?? 0) == 0)
                .accessibilityIdentifier("settings.diagnostics")
                .confirmationDialog("Delete diagnostic reports?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                    Button("Delete Reports", role: .destructive) { Task { await model.deleteDiagnostics() } }
                        .accessibilityIdentifier("settings.diagnostics.delete.confirm")
                } message: {
                    Text("The reports on this iPhone are removed. New ones are collected as the app runs.")
                }
            }
            .task { await model.refreshDiagnostics() }
        }
    }

    nonisolated static func countText(_ count: Int) -> String {
        count == 1 ? "1 report" : "\(count) reports"
    }
}
