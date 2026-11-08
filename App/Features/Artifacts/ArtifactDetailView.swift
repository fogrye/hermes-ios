import HermesChat
import HermesCore
import HermesMarkdown
import HermesMarkdownUI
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
    let images: MediaImageLoader
    let profile: String?
    let operations: ArtifactOperations

    @State private var tab = Tab.content
    /// Which text version is shown (`nil`: the newest).
    @State private var versionID: String?

    private var artifact: Artifact? { model.artifact(id: artifactID) }

    var body: some View {
        Group {
            if let artifact {
                page(artifact)
            } else {
                ContentUnavailableView("Artifact Not Found", systemImage: "square.stack.3d.up.slash")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(artifact?.title ?? "")
        .toolbar {
            if let artifact {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ArtifactMenu(
                            artifact: artifact, state: model.state(of: artifact), operations: operations,
                            version: selectedVersion(of: artifact)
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
        } else if let state, state.freshness == .missing || state.freshness == .deleted {
            if artifact.latestText != nil {
                textContent(artifact, note: "This file is no longer on the host. This is what the chat last wrote to it.")
            } else {
                ContentUnavailableView {
                    Label("Not on the Host", systemImage: "questionmark.folder")
                } description: {
                    Text("The file was removed after this chat made it.")
                }
            }
        } else if let store = operations.store, let entry = operations.hostEntry(artifact, state: state) {
            ArtifactFileBody(
                artifact: artifact, entry: entry, store: store, images: images, profile: profile, operations: operations, state: state
            )
            // A new listing or a new tool call re-reads the file.
            .id(entry.modified)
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
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.m)
                    .background(Theme.warningTint)
            }
            if artifact.versions.count > 1 {
                versionBar(artifact, selected: version)
            }
            if let pageKind, HTMLSandbox.isPreviewable(language: artifact.textLanguage, source: source) {
                CanvasPageFill(source: source, kind: pageKind)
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
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fadeTruncation()
            second
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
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
            Text(path).foregroundStyle(.tertiary)
        } else if let title = turns[artifact.first.turn]?.title, !title.isEmpty {
            Text("For “\(title)”").foregroundStyle(.tertiary)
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
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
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
    let images: MediaImageLoader
    let profile: String?
    let operations: ArtifactOperations
    let state: ArtifactFileState?

    var body: some View {
        switch entry.kind.preview {
        case .text:
            if let kind = markup {
                ArtifactMarkupFile(entry: entry, kind: kind, store: store, profile: profile)
            } else {
                ArtifactTextFile(entry: entry, store: store, profile: profile)
            }
        case .quickLook:
            if entry.kind == .image {
                ArtifactPicture(
                    artifact: artifact, images: images, fallback: { try? await store.download(entry) },
                    open: { Task { await operations.quickLook(artifact, state: state) } }
                )
            } else {
                ArtifactFileCard(artifact: artifact, entry: entry, operations: operations, state: state, opens: true)
            }
        case .downloadOnly, .none:
            ArtifactFileCard(artifact: artifact, entry: entry, operations: operations, state: state, opens: false)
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

    init(entry: FileEntry, store: FilesStore, profile: String?) {
        _model = State(initialValue: FilePreviewModel(entry: entry, service: store.service, profile: profile))
    }

    var body: some View {
        Group {
            switch model.content {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .document(document):
                FileDocumentView(document: document)
            case .binary:
                ContentUnavailableView("Can't Preview", systemImage: "doc.badge.gearshape", description: Text("This file isn't text."))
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
        .task { await model.load() }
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

    var body: some View {
        Group {
            if let text {
                CanvasPageFill(source: text, kind: HTMLSandbox.kind(forLanguage: kind) ?? .html)
            } else if let failure {
                ContentUnavailableView("Can't Open File", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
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

/// A picture, loaded the way the chat loads attachments; a tap opens it in Quick Look (zoom, share).
private struct ArtifactPicture: View {
    let artifact: Artifact
    let images: MediaImageLoader
    /// Where a picture the media endpoint refuses (outside its roots) is read from instead: a download of the file.
    let fallback: () async -> URL?
    let open: () -> Void

    @State private var image: UIImage?
    @State private var failed = false

    private var attachment: MessageAttachment {
        MessageAttachment(kind: .image, path: artifact.path ?? "", name: artifact.title)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(Theme.Spacing.l)
                    .onTapGesture(perform: open)
                    .accessibilityLabel(artifact.title)
                    .accessibilityAddTraits(.isButton)
            } else if failed {
                ContentUnavailableView("Couldn't Load Picture", systemImage: "photo")
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if let cached = images.cachedImage(for: attachment, maxPixel: 1600) {
                image = cached
                return
            }
            image = await images.image(for: attachment, maxPixel: 1600)
            if image == nil, let file = await fallback() {
                image = await Task.detached { (try? Data(contentsOf: file)).flatMap { UIImage(data: $0) } }.value
            }
            failed = image == nil
        }
        .accessibilityIdentifier("artifacts.detail.picture")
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

/// A file with nothing to show inside the app: what it is and the buttons that get it out (Open through Quick Look where the
/// system can show it, Share, Save to Files).
private struct ArtifactFileCard: View {
    let artifact: Artifact
    let entry: FileEntry
    let operations: ArtifactOperations
    let state: ArtifactFileState?
    let opens: Bool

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
            }
            VStack(spacing: Theme.Spacing.s) {
                if opens {
                    Button { Task { await operations.quickLook(artifact, state: state) } } label: {
                        Label("Open", systemImage: "eye").frame(maxWidth: 220)
                    }
                    .buttonStyle(.borderedProminent)
                    .onAccentLabel()
                    .accessibilityIdentifier("artifacts.detail.open")
                }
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
