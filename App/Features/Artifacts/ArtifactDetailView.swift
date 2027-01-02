import HermesChat
import HermesCore
import HermesMarkdown
import HermesMarkdownUI
import PDFKit
import QuickLook
import SwiftUI
import UIKit

/// One artifact on its own page: what it is now (the file from the host, the code or page as written), the changes the chat
/// made to it, and the ways to copy, share, save, open and go back to where the chat made it.
struct ArtifactDetailView: View {
    enum Tab: Hashable {
        case content, changes
    }

    let artifactID: String
    let model: ArtifactsModel
    let profile: String?
    let operations: ArtifactOperations
    /// The point of the artifact's history that a link in the chat belongs to ("Show in Chat" goes there); `nil` from the list.
    let anchor: ArtifactEvent?

    @State private var tab: Tab
    /// Which text version is shown (`nil`: the newest).
    @State private var versionID: String?
    /// A table or a contact is shown as its source (the "…" menu).
    @State private var showsSource = false

    /// `anchor` / `versionID`: opened by a link in the chat, at the version of the turn the link is in. `startsOnChanges`: opened
    /// by the tool row of an edit.
    init(
        artifactID: String,
        model: ArtifactsModel,
        profile: String?,
        operations: ArtifactOperations,
        anchor: ArtifactEvent? = nil,
        versionID: String? = nil,
        startsOnChanges: Bool = false
    ) {
        self.artifactID = artifactID
        self.model = model
        self.profile = profile
        self.operations = operations
        self.anchor = anchor
        _tab = State(initialValue: startsOnChanges ? .changes : .content)
        _versionID = State(initialValue: versionID)
    }

    private var artifact: Artifact? { model.artifact(id: artifactID) }

    var body: some View {
        Group {
            if let artifact {
                page(artifact)
            } else {
                ContentUnavailableView("Artifact Not Found", systemImage: "square.stack.3d.up.slash")
            }
        }
        .background(Theme.ground)
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(artifact?.title ?? "")
        .toolbar {
            if let artifact {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ArtifactMenu(
                            artifact: artifact, state: model.state(of: artifact), operations: operations,
                            version: selectedVersion(of: artifact), anchor: anchor,
                            source: sourceOptions(of: artifact)
                        )
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Artifact options")
                    .accessibilityIdentifier("artifacts.detail.menu")
                }
            }
        }
        .accessibilityIdentifier("artifacts.detail")
    }

    private func page(_ artifact: Artifact) -> some View {
        let state = model.state(of: artifact)
        let hasChanges = artifact.events.contains { $0.diff.map { !$0.isCreation } ?? false }
        return VStack(spacing: 0) {
            ArtifactHeader(artifact: artifact, state: state, turns: model.set.turns)
            if hasChanges, artifact.path != nil {
                Picker("View", selection: $tab) {
                    Text("Content").tag(Tab.content)
                    Text("Changes").tag(Tab.changes)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.s)
                .accessibilityIdentifier("artifacts.detail.tab")
            }
            Divider()
            if tab == .changes, hasChanges {
                ArtifactChangesView(artifact: artifact)
            } else {
                content(artifact, state: state)
            }
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ artifact: Artifact, state: ArtifactFileState?) -> some View {
        if artifact.path == nil, artifact.url == nil {
            textContent(artifact)
        } else if let url = artifact.url.flatMap(URL.init(string:)), artifact.path == nil {
            ArtifactWebImage(url: url)
        } else if let local = operations.localFile(artifact) {
            ArtifactLocalFile(
                artifact: artifact, url: local, operations: operations,
                tableHint: tableDelimiter(of: artifact), showsSource: showsSource
            )
        } else if let state, state.freshness == .missing || state.freshness == .deleted {
            if artifact.latestText != nil {
                textContent(artifact, note: "This file is no longer on the host. This is what the chat last wrote to it.")
            } else {
                ContentUnavailableView {
                    Label("Not on the Host", systemImage: "questionmark.folder")
                } description: {
                    Text(artifact.wasMade ? "The file was removed after this chat made it." : "This file isn't on the host any more.")
                }
            }
        } else if let store = operations.store, let entry = operations.hostEntry(artifact, state: state) {
            ArtifactFileBody(
                artifact: artifact, entry: entry, store: store, profile: profile, operations: operations, state: state,
                tableHint: tableDelimiter(of: artifact), showsSource: showsSource
            )
            // A new listing or a new tool call re-reads the file (a picture reloads itself when the host's time moves on:
            // a listing that only fills in the time must not start it over).
            .id(ArtifactPictureView.isPicture(entry) ? nil : entry.modified)
        } else if artifact.latestText != nil {
            textContent(artifact)
        } else {
            ContentUnavailableView(
                "Can't Open", systemImage: "folder.badge.questionmark",
                description: Text("This server doesn't offer file browsing.")
            )
        }
    }

    /// Code, or the last text a tool wrote to a file: highlighted and copyable. An html or svg page fills the space the page
    /// has (the canvas page, the same one the viewer shows), not a box inside a scrolling column.
    @ViewBuilder private func textContent(_ artifact: Artifact, note: String? = nil) -> some View {
        let version = selectedVersion(of: artifact)
        let source = version?.content ?? artifact.latestText ?? ""
        let pageKind = HTMLSandbox.kind(forLanguage: artifact.textLanguage)
        VStack(spacing: 0) {
            if let note {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.m)
                    .background(Theme.warningTint)
            }
            if artifact.versions.count > 1 {
                versionBar(artifact, selected: version)
            }
            if isContact(artifact), !showsSource {
                ContactFileView(
                    entry: FileEntry(name: artifact.title, path: artifact.title, isDirectory: false), source: .text(source)
                )
                .id(version?.id)
                .accessibilityIdentifier("artifacts.detail.text")
            } else if let delimiter = tableDelimiter(of: artifact), !showsSource {
                ArtifactInlineTable(source: source, hint: delimiter, versionID: version?.id) {
                    Task { await operations.share(artifact, version: version) }
                }
                .accessibilityIdentifier("artifacts.detail.text")
            } else if let pageKind, HTMLSandbox.isPreviewable(language: artifact.textLanguage, source: source) {
                CanvasPageFill(
                    source: source, kind: pageKind,
                    cover: PageCover(entry: FileEntry(name: artifact.title, path: artifact.title, isDirectory: false))
                )
                    .id(version?.id)
                    .accessibilityIdentifier("artifacts.detail.text")
            } else {
                ScrollView {
                    CodeBlockView(code: source, language: artifact.textLanguage, style: .message)
                        .id(version?.id)
                        .padding(Theme.Spacing.l)
                }
                .accessibilityIdentifier("artifacts.detail.text")
            }
        }
    }

    private func selectedVersion(of artifact: Artifact) -> ArtifactEvent? {
        let versions = artifact.versions
        return versions.first { $0.id == versionID } ?? versions.last
    }

    private func sourceOptions(of artifact: Artifact) -> ArtifactMenu.SourceOptions? {
        if isContact(artifact) { return .init(shown: .contact, showsSource: $showsSource) }
        return tableDelimiter(of: artifact) == nil ? nil : .init(shown: .table, showsSource: $showsSource)
    }

    /// A vCard: a file, an attachment or a ```vcard block.
    private func isContact(_ artifact: Artifact) -> Bool {
        guard artifact.url == nil || artifact.path != nil else { return false }
        if let language = artifact.language { return ["vcf", "vcard"].contains(language.lowercased()) }
        let mime = artifact.path == nil ? nil : operations.hostEntry(artifact, state: model.state(of: artifact))?.mimeType
        return FileKind(name: artifact.title, mimeType: mime) == .contact
    }

    /// The delimiter of an artifact that is a table (a CSV or TSV file, an attachment or a ```csv block), else `nil`.
    private func tableDelimiter(of artifact: Artifact) -> DelimitedText.Delimiter? {
        if let path = artifact.path {
            let mime = operations.hostEntry(artifact, state: model.state(of: artifact))?.mimeType
            return DelimitedText.declaredDelimiter(name: FilePaths.name(of: path), mimeType: mime)
        }
        guard artifact.url == nil else { return nil }
        return DelimitedText.declaredDelimiter(language: artifact.language)
            ?? DelimitedText.declaredDelimiter(name: artifact.title)
    }

    private func versionBar(_ artifact: Artifact, selected: ArtifactEvent?) -> some View {
        let versions = artifact.versions
        let number = (versions.firstIndex { $0.id == selected?.id } ?? versions.count - 1) + 1
        return HStack {
            Menu {
                ForEach(Array(versions.enumerated().reversed()), id: \.element.id) { offset, event in
                    Button {
                        versionID = event.id
                    } label: {
                        Text("Version \(offset + 1)" + (event.date.map { " · " + Artifact.time($0, now: .now) } ?? ""))
                    }
                }
            } label: {
                Label("Version \(number) of \(versions.count)", systemImage: "clock.arrow.circlepath")
                    .font(.footnote.weight(.medium))
            }
            .accessibilityIdentifier("artifacts.detail.versions")
            Spacer()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
    }
}

extension Artifact {
    /// The fence language to show the text with: a code block's own, else the file's extension.
    var textLanguage: String? {
        if let language { return language }
        let ext = FilePaths.extension(of: title)
        return ext.isEmpty ? nil : ext
    }
}

// MARK: - Header

/// What the artifact is and what the chat did to it: two lines of a fixed height, the second one the path (or what the host
/// found wrong with it, in its place).
private struct ArtifactHeader: View {
    let artifact: Artifact
    let state: ArtifactFileState?
    let turns: [Int: ArtifactTurn]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            Text(artifact.detailLine(turn: nil, state: state))
                .font(Font.meta(.footnote))
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .fadeTruncation()
            second
                .font(Font.meta(.caption))
                .lineLimit(1)
                .fadeMiddleTruncation()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("artifacts.detail.header")
    }

    @ViewBuilder private var second: some View {
        if let note = state?.freshness.note {
            Label(note, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        } else if let path = artifact.path ?? artifact.url {
            Text(path).foregroundStyle(Theme.ink3)
        } else if let title = turns[artifact.first.turn]?.title, !title.isEmpty {
            Text("For “\(title)”").foregroundStyle(Theme.ink3)
        } else {
            Text(" ")
        }
    }
}

// MARK: - Changes

/// The edits the chat made to a file, one diff per change, newest first.
private struct ArtifactChangesView: View {
    let artifact: Artifact

    var body: some View {
        let changes = artifact.events.filter { $0.diff.map { !$0.isCreation } ?? false }.reversed()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                ForEach(Array(changes)) { event in
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        HStack {
                            Text(label(of: event))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if let diff = event.diff {
                                Text("+\(diff.added) −\(diff.removed)")
                                    .font(Font.meta(.caption))
                                    .foregroundStyle(Theme.ink3)
                            }
                        }
                        CodeBlockView(code: event.diff?.text ?? "", language: "diff", style: .message)
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
        .accessibilityIdentifier("artifacts.detail.changes")
    }

    private func label(of event: ArtifactEvent) -> String {
        let action = event.action == .edited ? "Edited" : "Changed"
        guard let date = event.date else { return action }
        return "\(action) · \(Artifact.time(date, now: .now))"
    }
}

// MARK: - A file on the host

/// A file as the host has it: text in the app's own viewer (html and svg with their live preview), pictures in place,
/// documents, audio and video through Quick Look, anything else as a card with Share and Save.
private struct ArtifactFileBody: View {
    let artifact: Artifact
    let entry: FileEntry
    let store: FilesStore
    let profile: String?
    let operations: ArtifactOperations
    let state: ArtifactFileState?
    /// The file is a CSV or TSV (`nil`: it is not); `showsSource` asks for its text instead of the table.
    let tableHint: DelimitedText.Delimiter?
    let showsSource: Bool

    var body: some View {
        switch entry.kind.preview {
        case .text:
            if entry.kind == .contact, !showsSource {
                ContactFileView(entry: entry, source: .host(store))
                    .accessibilityIdentifier("artifacts.detail.file")
            } else if let tableHint, !showsSource {
                ArtifactHostTable(
                    entry: entry, store: store, profile: profile, hint: tableHint, artifact: artifact, operations: operations,
                    state: state
                )
            } else if let kind = markup {
                ArtifactMarkupFile(entry: entry, kind: kind, store: store, profile: profile)
            } else {
                ArtifactTextFile(entry: entry, store: store, profile: profile, artifact: artifact, operations: operations, state: state)
            }
        case .quickLook:
            if ArtifactPictureView.isPicture(entry) {
                ArtifactPictureView(source: .host(entry, store), modified: entry.modified)
            } else {
                ArtifactDownloadedQuickLook(entry: entry, store: store)
            }
        case .downloadOnly, .none:
            ArtifactFileCard(artifact: artifact, entry: entry, operations: operations, state: state)
        }
    }

    private var markup: String? {
        switch FilePaths.extension(of: entry.name) {
        case "html", "htm", "xhtml": "html"
        case "svg": "svg"
        default: nil
        }
    }
}

/// A text file through the Files preview model (Markdown rendered, source highlighted).
private struct ArtifactTextFile: View {
    @State private var model: FilePreviewModel
    let artifact: Artifact
    let operations: ArtifactOperations
    let state: ArtifactFileState?

    init(
        entry: FileEntry,
        store: FilesStore,
        profile: String?,
        artifact: Artifact,
        operations: ArtifactOperations,
        state: ArtifactFileState?
    ) {
        _model = State(initialValue: FilePreviewModel(entry: entry, service: store.service, profile: profile))
        self.artifact = artifact
        self.operations = operations
        self.state = state
    }

    var body: some View {
        Group {
            switch model.content {
            case .loading:
                FileLoadingView(entry: model.entry)
            case let .document(document):
                FileDocumentView(document: document)
            case .binary:
                ArtifactFileCard(artifact: artifact, entry: model.entry, operations: operations, state: state)
            case let .failed(message):
                FileFailureView(entry: model.entry, message: message) { Task { await model.load() } }
            }
        }
        .task { await model.load() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let document = model.document, document.isTruncated {
                FileTruncationNote(document: document) { Task { await operations.share(artifact, state: state) } }
            }
        }
        .toolbar {
            if model.isMarkdown, model.document != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await model.setShowsSource(!model.showsSource) }
                    } label: {
                        Image(systemName: model.showsSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                    }
                    .accessibilityLabel(model.showsSource ? "Show Rendered" : "Show Source")
                    .accessibilityIdentifier("artifacts.detail.source")
                }
            }
        }
        .accessibilityIdentifier("artifacts.detail.file")
    }
}

/// An html or svg file: its source with the live preview, read from the host.
private struct ArtifactMarkupFile: View {
    let entry: FileEntry
    let kind: String
    let store: FilesStore
    let profile: String?

    @State private var text: String?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let text {
                CanvasPageFill(source: text, kind: HTMLSandbox.kind(forLanguage: kind) ?? .html, cover: PageCover(entry: entry))
            } else if let failure {
                FileFailureView(entry: entry, message: failure) {
                    self.failure = nil
                    attempt += 1
                }
            } else {
                FileLoadingView(entry: entry)
            }
        }
        .task(id: attempt) {
            guard text == nil else { return }
            do {
                text = try await store.service.readText(path: entry.path, profile: profile).text
            } catch is CancellationError {
                return
            } catch {
                failure = FilesErrorText.describe(error)
            }
        }
        .accessibilityIdentifier("artifacts.detail.file")
    }
}

/// A picture the agent generated, at an address on the web.
private struct ArtifactWebImage: View {
    let url: URL

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case let .success(image): image.resizable().scaledToFit().padding(Theme.Spacing.l)
            case .failure: ContentUnavailableView("Couldn't Load Picture", systemImage: "photo")
            default: ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("artifacts.detail.picture")
    }
}

/// A file with nothing to show inside the app: what it is and the buttons that get it out (Share, Save to Files).
private struct ArtifactFileCard: View {
    let artifact: Artifact
    let entry: FileEntry
    let operations: ArtifactOperations
    let state: ArtifactFileState?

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
                    .fadeMiddleTruncation()
                Text(entry.detailText)
                    .font(Font.meta(.subheadline))
                    .foregroundStyle(Theme.ink3)
            }
            VStack(spacing: Theme.Spacing.s) {
                Button { Task { await operations.share(artifact, state: state) } } label: {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: 220)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("artifacts.detail.share")
                Button { Task { await operations.saveToFiles(artifact, state: state) } } label: {
                    Label("Save to Files", systemImage: "folder.badge.plus").frame(maxWidth: 220)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("artifacts.detail.save")
            }
            .controlSize(.large)
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("artifacts.detail.card")
    }
}

// MARK: - Quick Look inside the page

/// A document, audio or video file from the host: downloaded (with its progress), then shown by Quick Look inside the page.
private struct ArtifactDownloadedQuickLook: View {
    let entry: FileEntry
    let store: FilesStore

    @State private var file: URL?
    @State private var folder: TempFolder?
    @State private var failure: String?
    @State private var attempt = 0

    /// A file the store still holds from an earlier opening is on the page in the first frame, with no loader.
    init(entry: FileEntry, store: FilesStore) {
        self.entry = entry
        self.store = store
        _file = State(initialValue: store.keptFile(for: entry))
    }

    var body: some View {
        Group {
            if let url = file {
                InlineDocument(url: url, entry: entry)
            } else if let failure {
                FileFailureView(entry: entry, message: failure) {
                    self.failure = nil
                    attempt += 1
                }
            } else {
                FileLoadingView(entry: entry, progress: store.downloads[entry.path]?.progress) {
                    store.cancelDownload(entry.path)
                }
            }
        }
        .task(id: attempt) {
            guard file == nil, failure == nil else { return }
            do {
                let url = try await store.download(entry)
                guard !Task.isCancelled else { return }
                let kept = store.keep(url, for: entry)
                if kept == url { folder = TempFolder(url.deletingLastPathComponent()) }
                file = kept
            } catch is CancellationError {
                guard !Task.isCancelled else { return }
                failure = "The download was cancelled."
            } catch {
                failure = FilesErrorText.describe(error)
            }
        }
        // Closing the page stops the download it was waiting for.
        .onDisappear { if file == nil { store.cancelDownload(entry.path) } }
        .accessibilityIdentifier("artifacts.detail.quicklook")
    }
}

/// Removes the temporary folder of a downloaded file when the page that showed it goes.
private final class TempFolder {
    let url: URL

    init(_ url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url) }
}

/// `QLPreviewController` as a page's content: the document is drawn inside the page (zoom, pages, playback), not in a screen
/// of its own over it.
private struct InlineQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}

/// A downloaded document on the page. A PDF is drawn by PDFKit: it is there in the frame the file is (Quick Look shows a blank
/// page for as long as it takes to start). Any other document goes to Quick Look, whose first moments are covered by the
/// loading page, so the page is never blank.
private struct InlineDocument: View {
    let url: URL
    let entry: FileEntry

    @State private var pdf: PDFDocument?
    @State private var covered = true

    @MainActor private static var hasOpened = false

    init(url: URL, entry: FileEntry) {
        self.url = url
        self.entry = entry
        if FilePaths.extension(of: entry.name) == "pdf", let document = PDFDocument(url: url), !document.isLocked {
            _pdf = State(initialValue: document)
        }
    }

    var body: some View {
        if let pdf {
            InlinePDF(document: pdf)
                .ignoresSafeArea(edges: .bottom)
        } else {
            InlineQuickLook(url: url)
                .ignoresSafeArea(edges: .bottom)
                .overlay {
                    if covered {
                        FileLoadingView(entry: entry, caption: "Opening…")
                            .background(Theme.ground)
                            .transition(.opacity)
                    }
                }
                .task {
                    // Quick Look gives no signal when it has drawn: its first start in a run takes longest.
                    try? await Task.sleep(for: .seconds(Self.hasOpened ? 0.8 : 1.8))
                    Self.hasOpened = true
                    withAnimation(.smooth(duration: 0.25)) { covered = false }
                }
        }
    }
}

private struct InlinePDF: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = UIColor(Theme.surface)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

// MARK: - A file on this device

/// A file that has no host path yet (an attachment just sent): the same page, from the copy kept on this device.
private struct ArtifactLocalFile: View {
    let artifact: Artifact
    let url: URL
    let operations: ArtifactOperations
    let tableHint: DelimitedText.Delimiter?
    let showsSource: Bool

    @State private var text: LocalText = .loading
    @State private var table: DelimitedTable?

    private var wantsTable: Bool { tableHint != nil && !showsSource }

    private enum LocalText {
        case loading
        case document(FileDocument)
        case page(String)
        case failed
    }

    private var entry: FileEntry { FileEntry(name: artifact.title, path: url.path, isDirectory: false) }

    var body: some View {
        switch entry.kind.preview {
        case .text:
            if entry.kind == .contact, !showsSource {
                ContactFileView(entry: entry, source: .file(url))
                    .accessibilityIdentifier("artifacts.detail.file")
            } else {
                textBody
                    .task(id: wantsTable) { await load() }
                    .accessibilityIdentifier("artifacts.detail.file")
            }
        case .quickLook:
            if ArtifactPictureView.isPicture(entry) {
                ArtifactPictureView(source: .file(url))
            } else {
                InlineDocument(url: url, entry: entry)
                    .accessibilityIdentifier("artifacts.detail.quicklook")
            }
        case .downloadOnly, .none:
            ArtifactFileCard(artifact: artifact, entry: entry, operations: operations, state: nil)
        }
    }

    @ViewBuilder private var textBody: some View {
        if wantsTable {
            if let table {
                CSVTableView(table: table) { Task { await operations.share(artifact, state: nil) } }
            } else if case .failed = text {
                ArtifactFileCard(artifact: artifact, entry: entry, operations: operations, state: nil)
            } else {
                FileLoadingView(entry: entry)
            }
        } else {
            switch text {
            case .loading: FileLoadingView(entry: entry)
            case let .document(document): FileDocumentView(document: document)
            case let .page(source):
                CanvasPageFill(
                    source: source, kind: HTMLSandbox.kind(forLanguage: artifact.textLanguage) ?? .html, cover: PageCover(entry: entry)
                )
            case .failed:
                ArtifactFileCard(artifact: artifact, entry: entry, operations: operations, state: nil)
            }
        }
    }

    private func load() async {
        let url = url
        if wantsTable, let hint = tableHint {
            guard table == nil else { return }
            let parsed = await Task.detached(priority: .userInitiated) { () -> DelimitedTable? in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return DelimitedText.parse(data: data, hint: hint)
            }.value
            if let parsed { table = parsed } else { text = .failed }
            return
        }
        guard case .loading = text else { return }
        let entry = entry
        let isPage = HTMLSandbox.kind(forLanguage: artifact.textLanguage) != nil
        text = await Task.detached(priority: .userInitiated) { () -> LocalText in
            guard let data = try? Data(contentsOf: url), let string = String(data: data, encoding: .utf8) else { return .failed }
            if isPage { return .page(string) }
            return .document(FileDocument.make(
                name: entry.name, kind: entry.kind, text: string, isTruncated: false, byteSize: Int64(data.count)
            ))
        }.value
    }
}

/// What covers a page while its web view starts: the file's tile and name, as the loader shows them.
private struct PageCover: View {
    let entry: FileEntry

    var body: some View {
        FileLoadingView(entry: entry, caption: "Opening page…")
            .background(Theme.ground)
    }
}
