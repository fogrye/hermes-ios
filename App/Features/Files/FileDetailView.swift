import HermesCore
import HermesMarkdownUI
import SwiftUI

/// A file's own screen, for what Quick Look does not show: text (Markdown rendered, source highlighted, anything else
/// plain) and the card of a file that can only be downloaded.
struct FileDetailView: View {
    @State private var model: FilePreviewModel
    @Environment(\.filesSession) private var session
    @State private var toast: ToastMessage?

    init(entry: FileEntry, store: FilesStore, profile: String?) {
        _model = State(initialValue: FilePreviewModel(entry: entry, service: store.service, profile: profile))
    }

    private var entry: FileEntry { model.entry }

    var body: some View {
        content
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .toast($toast)
            .task { await model.load() }
            .safeAreaInset(edge: .bottom, spacing: 0) { truncationNote }
            .accessibilityIdentifier("files.detail")
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.content {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("files.detail.loading")
        case let .document(document):
            FileDocumentView(document: document)
        case .binary:
            BinaryCard(entry: entry, actions: actions)
        case let .failed(message):
            ContentUnavailableView {
                Label("Can't Open File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
        }
    }

    /// Said when the server cut the text at its preview cap: how much is shown, and the way to the rest.
    @ViewBuilder private var truncationNote: some View {
        if let document = model.document, document.isTruncated {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "scissors")
                    .foregroundStyle(.secondary)
                Text(
                    "Showing the first \(Self.size(FileText.previewLimit)) of \(Self.size(document.byteSize)). "
                        + "Download the file to read the rest."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Spacer(minLength: Theme.Spacing.s)
                Button("Share") { Task { await actions?.share(entry) } }
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("files.truncation.share")
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
            .background(.bar)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("files.truncated")
        }
    }

    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.isMarkdown, model.document != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.setShowsSource(!model.showsSource) }
                } label: {
                    Image(systemName: model.showsSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                }
                .accessibilityLabel(model.showsSource ? "Show Rendered" : "Show Source")
                .accessibilityIdentifier("files.detail.source")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                FileMenu(entry: entry, actions: actions, session: session)
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("File options")
            .accessibilityIdentifier("files.detail.menu")
        }
    }

    private var actions: FileActions? {
        session.map { session in FileActions(store: session.store) { toast = .error($0) } }
    }
}

/// A file that has nothing to show here: what it is, and the ways to get it.
private struct BinaryCard: View {
    let entry: FileEntry
    let actions: FileActions?
    @Environment(\.filesSession) private var session

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            Image(systemName: entry.symbolName)
                .font(.system(size: 56))
                .foregroundStyle(entry.symbolStyle)
                .accessibilityHidden(true)
            VStack(spacing: Theme.Spacing.xs) {
                Text(entry.name)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .truncationMode(.middle)
                Text(entry.detailText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(entry.isBrokenLink ? "This link points to something that no longer exists." : "This kind of file can't be previewed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if !entry.isBrokenLink {
                actionButtons
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("files.binary")
    }

    @ViewBuilder private var actionButtons: some View {
        if let download = session?.store.downloads[entry.path] {
            VStack(spacing: Theme.Spacing.s) {
                if let fraction = download.progress?.fraction {
                    ProgressView(value: fraction).frame(maxWidth: 220)
                } else {
                    ProgressView()
                }
                Button("Cancel", role: .cancel) { actions?.cancelDownload(entry) }
            }
        } else {
            VStack(spacing: Theme.Spacing.s) {
                Button { Task { await actions?.share(entry) } } label: {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: 220)
                }
                .buttonStyle(.borderedProminent)
                .onAccentLabel()
                .accessibilityIdentifier("files.binary.share")
                Button { Task { await actions?.saveToFiles(entry) } } label: {
                    Label("Save to Files", systemImage: "folder.badge.plus").frame(maxWidth: 220)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("files.binary.save")
            }
            .controlSize(.large)
        }
    }
}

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
                                .foregroundStyle(.tertiary)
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
