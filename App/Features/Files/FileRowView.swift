import HermesCore
import SwiftUI

/// One row of a folder: the glyph of its kind, name, and "size · date". Always two lines of the same height, so the rows of a
/// folder that is still loading (redacted copies of this row) and the real ones are laid out alike.
struct FileRowView: View {
    let entry: FileEntry
    var download: FileDownload?

    @ScaledMetric(relativeTo: .body) private var glyphWidth = 30

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: entry.symbolName)
                .font(.title2)
                .foregroundStyle(entry.symbolStyle)
                .frame(width: glyphWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(entry.name)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            trailing
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trailing: some View {
        if let download {
            DownloadRing(progress: download.progress)
        } else if entry.isDirectory {
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    /// The insets of a row in a window that is short (a phone on its side): the default 13 pt above and below its two lines
    /// would leave four rows on the small phone.
    static let compactInsets = EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16)

    /// A row that stands in for a file while the folder loads.
    static let placeholder = FileEntry(
        name: "placeholder.name",
        path: "/placeholder",
        isDirectory: false,
        size: 1_000,
        modified: .distantPast
    )
}

/// A circular progress mark (indeterminate until the server says how big the file is).
struct DownloadRing: View {
    let progress: TransferProgress?

    var body: some View {
        Group {
            if let fraction = progress?.fraction {
                ProgressView(value: fraction).progressViewStyle(.circular)
            } else {
                ProgressView()
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityLabel("Downloading")
    }
}

extension FileEntry {
    /// "12 KB · Nov 5, 2026"; a folder has only a date.
    var detailText: String {
        var parts: [String] = []
        if let size { parts.append(Self.sizeFormatter.string(fromByteCount: size)) }
        if let modified { parts.append(modified.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? (isBrokenLink ? "Broken link" : " ") : parts.joined(separator: " · ")
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    var symbolName: String { kind.symbolName }
    var symbolStyle: Color { kind.symbolColor }
}

extension FileKind {
    var symbolName: String {
        switch self {
        case .folder: "folder.fill"
        case .brokenLink: "exclamationmark.triangle.fill"
        case .markdown: "doc.richtext"
        case .text: "doc.text"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .image: "photo"
        case .pdf: "doc.fill"
        case .document: "doc.text.fill"
        case .audio: "waveform"
        case .video: "film"
        case .archive: "doc.zipper"
        case .binary: "doc.badge.gearshape"
        case .unknown: "doc"
        }
    }

    var symbolColor: Color {
        switch self {
        case .folder: .accentColor
        case .brokenLink: .red
        case .markdown, .text, .unknown: .secondary
        case .code: .indigo
        case .image: .teal
        case .pdf: .red
        case .document: .blue
        case .audio: .pink
        case .video: .purple
        case .archive: .brown
        case .binary: .gray
        }
    }
}
