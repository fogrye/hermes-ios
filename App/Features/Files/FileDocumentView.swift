import HermesCore
import HermesMarkdownUI
import SwiftUI

/// A text file on screen, drawn lazily: Markdown block by block, source and plain text chunk by chunk.
struct FileDocumentView: View {
    let document: FileDocument

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        switch document.body {
        case let .markdown(blocks):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ForEach(blocks) { MarkdownBlockRow(block: $0.block, style: .message) }
                }
                .padding(Theme.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("files.markdown")
        case let .code(language, lines):
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.chunks) { chunk in
                        HStack(alignment: .top, spacing: Theme.Spacing.m) {
                            Text(chunk.numbers)
                                .foregroundStyle(Theme.ink3)
                                .multilineTextAlignment(.trailing)
                                .frame(minWidth: CGFloat(lines.digits) * 8, alignment: .trailing)
                                .accessibilityHidden(true)
                            Text(chunk.text)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .textSelection(.enabled)
                    }
                }
                .font(.system(.footnote, design: .monospaced))
                .padding(Theme.Spacing.m)
            }
            // A file that is smaller than the page sits at its top-leading corner (a scroll view of both axes centres it).
            .defaultScrollAnchor(.topLeading)
            .accessibilityLabel(language)
            .accessibilityIdentifier("files.code")
        case let .plain(lines):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.chunks) { chunk in
                        Text(chunk.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .font(.system(.footnote, design: .monospaced))
                .padding(Theme.Spacing.l)
            }
            .accessibilityIdentifier("files.plain")
        }
    }
}

/// Said when the server cut the text at its preview cap: how much is shown, and the way to the rest.
struct FileTruncationNote: View {
    let document: FileDocument
    let share: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "scissors")
                .foregroundStyle(Theme.ink3)
            Text(
                "Showing the first \(Self.size(FileText.previewLimit)) of \(Self.size(document.byteSize)). "
                    + "Download the file to read the rest."
            )
            .font(.footnote)
            .foregroundStyle(Theme.ink3)
            Spacer(minLength: Theme.Spacing.s)
            Button("Share", action: share)
                .font(.footnote.weight(.semibold))
                .accessibilityIdentifier("files.truncation.share")
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .background(Theme.surface)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("files.truncated")
    }

    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}
