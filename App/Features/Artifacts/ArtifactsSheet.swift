import HermesChat
import HermesCore
import HermesMarkdown
import HermesMarkdownUI
import SwiftUI
import UIKit

/// A request to open the artifacts of a chat: all of them, or one turn's.
struct ArtifactsRequest: Identifiable, Equatable {
    let id = UUID()
    var turn: Int?
}

extension View {
    /// The artifacts sheet of a chat screen (the "…" menu's Artifacts, and the button of a turn).
    func artifactsSheet(_ request: Binding<ArtifactsRequest?>, chat: ChatViewModel) -> some View {
        modifier(ArtifactsSheetPresenter(request: request, chat: chat))
    }
}

/// Presents the sheet and runs what it asked for once the sheet is gone: a sheet cannot open another sheet (the file browser)
/// or move the transcript behind it.
private struct ArtifactsSheetPresenter: ViewModifier {
    @Binding var request: ArtifactsRequest?
    let chat: ChatViewModel
    @State private var pending: ArtifactsSheetAction?
    @Environment(\.filesStore) private var filesStore
    @Environment(\.openFiles) private var openFiles

    func body(content: Content) -> some View {
        content.sheet(item: $request, onDismiss: runPending) { request in
            ArtifactsSheet(
                model: chat.makeArtifactsModel(turn: request.turn, files: filesStore),
                profile: chat.target.profile, canMention: true, choose: { action in
                    pending = action
                    self.request = nil
                }
            )
        }
    }

    private func runPending() {
        guard let action = pending else { return }
        pending = nil
        switch action {
        case let .show(itemID): chat.showInTranscript(itemID: itemID)
        case let .openInFiles(path): openFiles(chat.filesLaunch(revealing: path))
        case let .mention(path): chat.mentionArtifact(path: path)
        }
    }
}

/// The artifacts of a chat: files the agent made or changed, pictures and files it delivered, code and pages it wrote,
/// what you attached; grouped by kind or by turn. A row opens the artifact's own page.
struct ArtifactsSheet: View {
    @State private var model: ArtifactsModel
    let profile: String?
    let canMention: Bool
    let choose: (ArtifactsSheetAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.filesStore) private var filesStore
    @State private var path: [String] = []
    @State private var toast: ToastMessage?
    /// The canvas on screen full screen (a canvas row opens the viewer, not a page of the stack).
    @State private var canvas: CanvasDocument?

    init(
        model: ArtifactsModel,
        profile: String?,
        canMention: Bool,
        choose: @escaping (ArtifactsSheetAction) -> Void
    ) {
        _model = State(initialValue: model)
        self.profile = profile
        self.canMention = canMention
        self.choose = choose
    }

    private var operations: ArtifactOperations {
        ArtifactOperations(store: filesStore, report: { toast = $0 }, choose: choose, canMention: canMention)
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle(model.turnFilter == nil ? "Artifacts" : "This Turn")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(for: String.self) { id in
                    ArtifactDetailView(artifactID: id, model: model, profile: profile, operations: operations)
                }
        }
        .toast($toast)
        .fullScreenCover(item: $canvas) { document in
            CanvasViewer(document: document) { version in
                if let anchor = version.anchor {
                    Button("Show in Chat", systemImage: "text.bubble") { operations.choose(.show(itemID: anchor)) }
                }
            }
        }
        .task { await model.refresh() }
        .presentationDetents([.large])
        .accessibilityIdentifier("artifacts.sheet")
    }

    // MARK: List

    @ViewBuilder private var list: some View {
        if !model.isLoaded {
            ArtifactsPlaceholder()
        } else if model.isEmpty {
            ContentUnavailableView {
                Label(model.turnFilter == nil ? "No Artifacts Yet" : "Nothing in This Turn", systemImage: "square.stack.3d.up")
            } description: {
                Text("Files, pictures, code and canvases from this chat show up here.")
            } actions: {
                if model.turnFilter != nil {
                    Button("Show All Artifacts") { model.turnFilter = nil }
                }
            }
            .accessibilityIdentifier("artifacts.empty")
        } else {
            List {
                if let title = model.turnTitle {
                    Section {
                        Text(title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } header: {
                        Text("Your message")
                    }
                }
                ForEach(model.sections) { section in
                    Section {
                        ForEach(section.rows) { row in
                            Group {
                                if let document = row.artifact.canvasDocument {
                                    Button { canvas = document } label: {
                                        ArtifactRowView(row: row, state: model.state(of: row.artifact))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    NavigationLink(value: row.artifact.id) {
                                        ArtifactRowView(row: row, state: model.state(of: row.artifact))
                                    }
                                }
                            }
                            .contextMenu {
                                ArtifactMenu(artifact: row.artifact, state: model.state(of: row.artifact), operations: operations)
                            }
                            .accessibilityIdentifier("artifacts.row.\(row.artifact.id)")
                        }
                    } header: {
                        if let title = section.title {
                            Text(title).lineLimit(1)
                        }
                    }
                }
            }
            .accessibilityIdentifier("artifacts.list")
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
                .accessibilityIdentifier("artifacts.done")
        }
        if model.isLoaded, !model.isEmpty || model.turnFilter != nil {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if model.turnFilter != nil {
                        Button("All Artifacts", systemImage: "square.stack.3d.up") { model.turnFilter = nil }
                            .accessibilityIdentifier("artifacts.all")
                    } else {
                        Picker("Group", selection: $model.grouping) {
                            ForEach(ArtifactsModel.Grouping.allCases) { Text($0.title).tag($0) }
                        }
                    }
                } label: {
                    Image(systemName: model.turnFilter == nil ? "line.3.horizontal.decrease" : "square.stack.3d.up")
                }
                .accessibilityLabel(model.turnFilter == nil ? "Group" : "Show All Artifacts")
                .accessibilityIdentifier("artifacts.group")
            }
        }
    }
}

/// One row: the glyph of what it is, its name, and a second line saying what happened. Always two lines, so what the host
/// reports later (the size, "Changed") only fills in the line.
struct ArtifactRowView: View {
    let row: ArtifactsModel.Row
    let state: ArtifactFileState?

    @ScaledMetric(relativeTo: .body) private var glyphWidth = 30

    private var artifact: Artifact { row.artifact }

    var body: some View {
        ArtifactRowLayout(title: artifact.title, detail: detail) {
            if let document = artifact.canvasDocument, let newest = document.versions.last {
                // A canvas is shown, not named by a glyph: a small picture of the page (the box is there in the first frame).
                CanvasThumbnail(source: newest.source, kind: document.kind)
            } else {
                Image(systemName: artifact.symbolName)
                    .font(.title2)
                    .foregroundStyle(artifact.symbolColor)
                    .frame(width: glyphWidth)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: Text {
        let line = Text(artifact.detailLine(turn: row.turn, state: state)).foregroundStyle(.secondary)
        guard let note = state?.freshness.rowNote else { return line }
        return Text("\(line)\(Text(" · \(note)").foregroundStyle(.orange))")
    }
}

/// The layout of an artifact row, shared by the real rows and the placeholder rows of a first load: a leading picture, the
/// name, and one line saying what happened.
struct ArtifactRowLayout<Leading: View>: View {
    let title: String
    let detail: Text
    @ViewBuilder var leading: Leading

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            leading
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(title)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail
                    .font(.caption)
                    .lineLimit(1)
                    .fadeTruncation()
            }
        }
    }
}

/// What the sheet shows while the artifacts are derived (the first opening of a chat): rows of the real layout with sample
/// text, redacted, in a section like the first group of the real list.
private struct ArtifactsPlaceholder: View {
    @ScaledMetric(relativeTo: .body) private var glyphWidth = 30

    private static let rows = [
        ("report-q3.csv", "Created · edited twice · 10:10 · 2.4 KB"),
        ("notes/meeting.md", "Created · 09:41 · 1.1 KB"),
        ("Sync overview", "Created · 3 versions"),
        ("build.sh", "Created · edited once · 08:55 · 312 bytes"),
        ("architecture.png", "Created · 08:20 · 48 KB"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(Self.rows, id: \.0) { row in
                    ArtifactRowLayout(title: row.0, detail: Text(row.1).foregroundStyle(.secondary)) {
                        Image(systemName: "doc.text").font(.title2).frame(width: glyphWidth)
                    }
                }
            } header: {
                Text("Files")
            }
        }
        .redacted(reason: .placeholder)
        .scrollDisabled(true)
        .allowsHitTesting(false)
        .accessibilityLabel("Loading artifacts")
        .accessibilityIdentifier("artifacts.loading")
    }
}

/// The long-press menu of a row and the "…" of a page.
struct ArtifactMenu: View {
    let artifact: Artifact
    let state: ArtifactFileState?
    let operations: ArtifactOperations
    var version: ArtifactEvent?
    /// Where "Show in Chat" goes when it is not the newest appearance (the point a link in the chat belongs to).
    var anchor: ArtifactEvent?
    /// A CSV or TSV page: the table or its source, and whether the first column stays put.
    var table: TableOptions?

    struct TableOptions {
        var showsSource: Binding<Bool>
    }

    @AppStorage(CSVTablePreferences.pinsFirstColumnKey) private var pinsFirstColumn = true

    var body: some View {
        if let table {
            Button(
                table.showsSource.wrappedValue ? "Show Table" : "Show Source",
                systemImage: table.showsSource.wrappedValue ? "tablecells" : "chevron.left.forwardslash.chevron.right"
            ) {
                table.showsSource.wrappedValue.toggle()
            }
            .accessibilityIdentifier("artifacts.detail.source")
            if !table.showsSource.wrappedValue {
                Toggle("Pin First Column", systemImage: "sidebar.leading", isOn: $pinsFirstColumn)
                    .accessibilityIdentifier("artifacts.detail.pinColumn")
            }
            Divider()
        }
        if operations.localFile(artifact) == nil {
            Button(artifact.path == nil && artifact.url == nil ? "Copy" : "Copy Path", systemImage: "doc.on.doc") {
                operations.copy(artifact, version: version)
            }
        }
        if artifact.path != nil, artifact.latestText != nil {
            Button("Copy Text", systemImage: "doc.on.clipboard") {
                if let text = version?.content ?? artifact.latestText { UIPasteboard.general.string = text }
            }
        }
        if operations.isHostPicture(artifact) {
            Button("Copy Image", systemImage: "photo.on.rectangle") { Task { await operations.copyImage(artifact, state: state) } }
        }
        Button("Share", systemImage: "square.and.arrow.up") { Task { await operations.share(artifact, state: state, version: version) } }
        if artifact.url == nil {
            Button("Save to Files", systemImage: "folder.badge.plus") {
                Task { await operations.saveToFiles(artifact, state: state, version: version) }
            }
        }
        if operations.isHostPicture(artifact) {
            Button("Save to Photos", systemImage: "square.and.arrow.down") {
                Task { await operations.saveToPhotos(artifact, state: state) }
            }
        }
        Divider()
        if operations.canShowInFiles(artifact), let path = artifact.path {
            Button("Open in Files", systemImage: "folder") { operations.choose(.openInFiles(path: path)) }
        }
        let target = anchor ?? version ?? artifact.latest
        if operations.canShowInChat, !target.itemID.isEmpty {
            Button("Show in Chat", systemImage: "text.bubble") { operations.choose(.show(itemID: target.itemID)) }
        }
        if operations.canMention(artifact), let path = artifact.path {
            Button("Mention in Chat", systemImage: "at") { operations.choose(.mention(path: path)) }
        }
    }
}
