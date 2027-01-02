import HermesCore
import SwiftUI
import UIKit

/// One row of a folder: the glyph of its kind, name, and "size · date". Always two lines of the same height, so the rows of a
/// folder that is still loading (redacted copies of this row) and the real ones are laid out alike.
struct FileRowView: View {
    let entry: FileEntry
    var download: FileDownload?

    @ScaledMetric(relativeTo: .body) private var tileSide = 40

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            let look = entry.tileLook
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(look.fill)
                .frame(width: tileSide, height: tileSide)
                .overlay {
                    if let label = entry.extensionLabel {
                        Text(label)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(look.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 2)
                    } else {
                        Image(systemName: entry.symbolName)
                            .font(.system(size: 18))
                            .foregroundStyle(look.ink)
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(entry.name)
                    .font(.system(.body, weight: .medium))
                    .lineLimit(1)
                    .fadeMiddleTruncation()
                Text(entry.detailText)
                    .font(Font.meta(.caption))
                    .foregroundStyle(Theme.ink3)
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
        }
    }

    /// The insets of a row in a window that is short (a phone on its side): the default 13 pt above and below its two lines
    /// would leave four rows on the small phone.
    /// 10 above and below the 40 pt tile: a 60 pt row, as the board has it.
    static let insets = EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
    static let compactInsets = EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)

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
    /// "1.8 KB · 9:12": mono metadata. The time reads as the time of day today, "Yesterday", the weekday this week, else the date.
    var detailText: String {
        var parts: [String] = []
        if let size { parts.append(Self.sizeFormatter.string(fromByteCount: size)) }
        if let modified { parts.append(Self.when(modified, now: .now)) }
        return parts.isEmpty ? (isBrokenLink ? "Broken link" : " ") : parts.joined(separator: " · ")
    }

    static func when(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now) ?? now) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days >= 0, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return date.formatted(.dateTime.month(.abbreviated).day()) }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    /// The mono label in a file's tile ("SH", "PDF"); folders show a glyph.
    var extensionLabel: String? {
        guard !isDirectory, !isBrokenLink else { return nil }
        let ext = FilePaths.extension(of: name).uppercased()
        return ext.isEmpty ? nil : String(ext.prefix(4))
    }

    /// Tile and label colors: neutral, with a tint for pictures, tables and PDFs and an ink tile for code.
    var tileLook: (fill: Color, ink: Color) {
        let ext = FilePaths.extension(of: name).lowercased()
        if ["csv", "tsv", "xlsx"].contains(ext) { return (Color.tile(0xE3F1EA, 0x1B3A2D), Color.tile(0x1D6B47, 0x7FD6A8)) }
        switch kind {
        case .image: return (Color.tile(0xE7E3F7, 0x2B2548), Color.tile(0x4B3A99, 0xB9A8FF))
        case .pdf: return (Color.tile(0xF7E4E2, 0x3F211E), Color.tile(0x9A2B1E, 0xFF8A7F))
        case .code: return (Color.tile(0x111113, 0x2A2A2F), Color.tile(0xF2F2F3, 0xF2F2F3))
        case .brokenLink: return (Theme.fill, .red)
        default: return (Theme.fill, Color.tile(0x55555C, 0xA3A3AB))
        }
    }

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
        case .contact: "person.crop.circle"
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
        case .folder: Theme.ink
        case .brokenLink: .red
        default: Theme.ink
        }
    }
}

private extension Color {
    static func tile(_ light: UInt32, _ dark: UInt32) -> Color {
        Theme.dynamic(light: light, dark: dark)
    }
}
