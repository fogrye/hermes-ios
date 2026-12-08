import HermesCore
import SwiftUI

/// What a file page shows from its first frame until the file is there, for every kind (PDF, Office and other Quick Look
/// documents, pictures, tables, text, code, pages): the file's tile, name and "size · date", a progress bar (filled by the bytes
/// when the host said how many to expect, running otherwise) and one caption line. The page is the same size and the pieces
/// sit in the same places whatever is known, so the content replaces it in place. `onCancel` adds a Cancel button for a
/// download; its room is kept when there is none.
struct FileLoadingView: View {
    let entry: FileEntry
    var progress: TransferProgress?
    /// Replaces the words under the bar ("Opening…" once the bytes are there).
    var caption: String?
    var onCancel: (() -> Void)?

    @ScaledMetric(relativeTo: .body) private var tileSide = 64

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            let look = entry.tileLook
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(look.fill)
                .frame(width: tileSide, height: tileSide)
                .overlay {
                    if let label = entry.extensionLabel {
                        Text(label)
                            .font(.system(size: 16, weight: .medium, design: .monospaced))
                            .foregroundStyle(look.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .padding(.horizontal, 4)
                    } else {
                        Image(systemName: entry.symbolName)
                            .font(.system(size: 28))
                            .foregroundStyle(look.ink)
                    }
                }
                .padding(.bottom, Theme.Spacing.xs)
            Text(entry.name)
                .font(.system(.headline))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(entry.detailText)
                .font(Font.meta(.caption))
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
            Group {
                if let fraction = progress?.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                }
            }
            .progressViewStyle(.linear)
            .frame(width: 220)
            .padding(.top, Theme.Spacing.m)
            Text(caption ?? Self.caption(for: progress))
                .font(Font.meta(.caption))
                .monospacedDigit()
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
            Button("Cancel", role: .cancel) { onCancel?() }
                .font(.footnote)
                .opacity(onCancel == nil ? 0 : 1)
                .disabled(onCancel == nil)
                .accessibilityHidden(onCancel == nil)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artifacts.detail.loading")
    }

    /// "Loading…", then the bytes that are in: "1.2 MB of 8 MB", or "Loading… 1.2 MB" when the total is not known.
    static func caption(for progress: TransferProgress?) -> String {
        guard let progress, progress.completed > 0 else { return "Loading…" }
        let done = bytes.string(fromByteCount: progress.completed)
        guard let total = progress.total, total > 0 else { return "Loading… \(done)" }
        return "\(done) of \(bytes.string(fromByteCount: total))"
    }

    private static let bytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

/// A file that could not be had: the reason and Try Again, in the room the loader had.
struct FileFailureView: View {
    let entry: FileEntry
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Can't Open File", systemImage: "exclamationmark.triangle")
        } description: {
            Text("\(entry.name)\n\(message)")
        } actions: {
            Button("Try Again", action: retry)
                .accessibilityIdentifier("artifacts.detail.retry")
        }
        .accessibilityIdentifier("artifacts.detail.failed")
    }
}
