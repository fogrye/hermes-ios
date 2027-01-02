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
                profile: chat.target.profile, canMention: true, chatTitle: chat.title,
                isReplying: chat.composer.isTurnRunning, choose: { action in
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
    var chatTitle = ""
    /// The chat's turn is running. A bubble that still streams has no artifacts yet, so the list is read again when it ends.
    let isReplying: Bool
    let choose: (ArtifactsSheetAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.filesStore) private var filesStore
    @State private var path: [String] = []
    @State private var toast: ToastMessage?
    @State private var filter: ArtifactFilter = .all
    /// The canvas on screen full screen (a canvas row opens the viewer, not a page of the stack).
    @State private var canvas: CanvasDocument?

    init(
        model: ArtifactsModel,
        profile: String?,
        canMention: Bool,
        chatTitle: String = "",
        isReplying: Bool,
        choose: @escaping (ArtifactsSheetAction) -> Void
    ) {
        self.chatTitle = chatTitle
        self.isReplying = isReplying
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
                .background(Theme.ground)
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
        .task(id: isReplying) { await model.refresh() }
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
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    filterChips
                    LazyVGrid(columns: ArtifactCard.columns, spacing: Theme.Spacing.m) {
                        ForEach(shown) { artifact in card(artifact) }
                    }
                    if let earlier = model.earlierCount {
                        earlierFooter(count: earlier)
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.l)
            }
            .accessibilityIdentifier("artifacts.list")
        }
    }

    private var shown: [Artifact] { model.visibleArtifacts.filter { filter.includes($0) } }

    private var filterChips: some View {
        HStack(spacing: Theme.Spacing.s) {
            ForEach(ArtifactFilter.allCases) { option in
                let isOn = option == filter
                Button { filter = option } label: {
                    Text(option.title)
                        .font(.system(.subheadline, weight: .medium))
                        .foregroundStyle(isOn ? Theme.ground : Theme.ink)
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(minHeight: 32)
                        .background(isOn ? Theme.ink : Theme.fill, in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityIdentifier("artifacts.filter.\(option.rawValue)")
            }
        }
    }

    private func card(_ artifact: Artifact) -> some View {
        let state = model.state(of: artifact)
        return Group {
            if let document = artifact.canvasDocument {
                Button { canvas = document } label: { ArtifactCard(artifact: artifact, state: state, files: filesStore) }
                    .buttonStyle(.plain)
            } else {
                NavigationLink(value: artifact.id) { ArtifactCard(artifact: artifact, state: state, files: filesStore) }
                    .buttonStyle(.plain)
            }
        }
        .contextMenu { ArtifactMenu(artifact: artifact, state: state, operations: operations) }
        .accessibilityIdentifier("artifacts.row.\(artifact.id)")
    }

    private func earlierFooter(count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock")
                .font(.system(size: 15))
                .foregroundStyle(Theme.ink2)
            Text(count == 1 ? "1 more from earlier turns" : "\(count) more from earlier turns")
                .font(.subheadline)
                .foregroundStyle(Theme.ink2)
            Spacer(minLength: 0)
            Button("Show All") { model.turnFilter = nil }
                .font(.system(.subheadline, weight: .medium))
                .foregroundStyle(Theme.signalInk)
                .accessibilityIdentifier("artifacts.all")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(model.turnFilter == nil ? "Artifacts" : "This Turn")
                    .font(.system(.body, weight: .semibold))
                Text(subtitle)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .fadeTruncation()
            }
            .accessibilityElement(children: .combine)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(role: .confirm) { dismiss() } label: { Image(systemName: "checkmark") }
                .buttonStyle(.glassProminent)
                .accessibilityLabel("Done")
                .accessibilityIdentifier("artifacts.done")
        }
    }

    /// "Chat title · 6": the chat and how many artifacts the list holds (a space until the list is derived).
    private var subtitle: String {
        guard model.isLoaded else { return " " }
        let count = model.visibleArtifacts.count
        return chatTitle.isEmpty ? "\(count)" : "\(chatTitle) · \(count)"
    }
}

/// The chips above the grid.
enum ArtifactFilter: String, CaseIterable, Identifiable {
    case all, code, pictures, canvases

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .code: "Code"
        case .pictures: "Pictures"
        case .canvases: "Canvases"
        }
    }

    func includes(_ artifact: Artifact) -> Bool {
        switch self {
        case .all: true
        case .code: artifact.kind == .code || artifact.fileKind == .code
        case .pictures: artifact.fileKind == .image
        case .canvases: artifact.kind == .page
        }
    }
}

extension ArtifactsModel {
    /// With one turn shown: how many artifacts the chat has besides it.
    var earlierCount: Int? {
        guard turnFilter != nil else { return nil }
        let rest = set.artifacts.count - visibleArtifacts.count
        return rest > 0 ? rest : nil
    }
}

/// One card of the grid: a 120 pt picture of the artifact (the page, the picture, the code, the text) over its name and a mono
/// line saying what it is. The box is there in the first frame; pictures and pages replace their placeholder in place.
struct ArtifactCard: View {
    static let columns = [GridItem(.flexible(), spacing: Theme.Spacing.m), GridItem(.flexible(), spacing: Theme.Spacing.m)]

    let artifact: Artifact
    let state: ArtifactFileState?
    let files: FilesStore?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ArtifactPreview(artifact: artifact, state: state, files: files)
                .frame(height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(artifact.title)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fadeMiddleTruncation()
                Text(meta)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .fadeTruncation()
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
        .padding(.horizontal, 8)
        .padding(.bottom, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// "canvas · v3 of 3", "picture · 106 KB", "code · +18 −31", "file · 4.2 KB".
    private var meta: String {
        var kind = "file"
        var detail: String?
        let size = state?.freshness.isProblem == true ? nil : state?.entry?.size.map { Self.sizes.string(fromByteCount: $0) }
        if artifact.kind == .page {
            kind = "canvas"
            let versions = artifact.events.filter { $0.content != nil }.count
            if versions > 1 { detail = "v\(versions) of \(versions)" }
        } else if artifact.fileKind == .image {
            kind = "picture"
            detail = size
        } else if artifact.kind == .code || artifact.fileKind == .code {
            kind = "code"
            let changes = artifact.events.compactMap(\.diff).filter { !$0.isCreation }
            let added = changes.reduce(0) { $0 + $1.added }
            let removed = changes.reduce(0) { $0 + $1.removed }
            detail = added + removed > 0 ? "+\(added) −\(removed)" : size
        } else {
            detail = size
        }
        return detail.map { "\(kind) · \($0)" } ?? kind
    }

    private static let sizes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

/// The picture on a card.
private struct ArtifactPreview: View {
    let artifact: Artifact
    let state: ArtifactFileState?
    let files: FilesStore?
    /// The head of a host file the chat holds no text of (read off the main actor; the card's box does not change meanwhile).
    @State private var hostText: String?

    private var text: String? { artifact.latestText ?? hostText }

    var body: some View {
        content.task(id: state?.entry?.path) { await loadHostText() }
    }

    @ViewBuilder private var content: some View {
        if let document = artifact.canvasDocument, let newest = document.versions.last {
            ZStack {
                Color(red: 0.98, green: 0.98, blue: 0.976)
                GeometryReader { proxy in
                    CanvasThumbnail(source: newest.source, kind: document.kind, framed: false)
                        .scaleEffect(proxy.size.width / CanvasThumbnail.size.width, anchor: .topLeading)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                        .clipped()
                }
                .padding(12) // the board's 12 pt page inset, so the preview's rounded corner never clips the title
            }
        } else if artifact.fileKind == .image {
            CardPicture(entry: state?.entry, files: files)
        } else if artifact.kind == .code || artifact.fileKind == .code, let lines = CodeLines(artifact: artifact, text: text) {
            lines.view
        } else if let text, !text.isEmpty {
            excerpt(text)
        } else {
            Image(systemName: artifact.symbolName)
                .font(.title2)
                .foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.fill)
        }
    }

    /// A text or Markdown file: its first line in bold, the rest as a short excerpt.
    private func excerpt(_ text: String) -> some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.drop { $0 == "#" || $0 == " " } }
        let head = lines.first.map(String.init) ?? ""
        let rest = lines.dropFirst().prefix(6).joined(separator: " ")
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: head)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            Text(verbatim: rest)
                .font(.system(size: 11))
                .foregroundStyle(Theme.ink2)
                .lineLimit(5)
                .fadeTruncation()
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.fill)
    }

    private func loadHostText() async {
        guard artifact.latestText == nil, hostText == nil, let entry = state?.entry, let files,
              entry.kind.preview == .text, (entry.size ?? 0) < 512_000 else { return }
        guard let url = try? await files.download(entry) else { return }
        let head = await Task.detached(priority: .utility) { () -> String? in
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 1500) else { return nil }
            // A multi-byte character may be cut at the end.
            return String(bytes: data, encoding: .utf8) ?? String(bytes: data.dropLast(3), encoding: .utf8)
        }.value
        if !Task.isCancelled { hostText = head }
    }
}

/// A host picture's thumbnail: the placeholder gradient until the bytes are decoded, then the picture in its place.
private struct CardPicture: View {
    let entry: FileEntry?
    let files: FilesStore?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.23, green: 0.29, blue: 0.39), Color(red: 0.42, green: 0.36, blue: 0.48),
                    Color(red: 0.70, green: 0.48, blue: 0.36),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        .overlay {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            }
        }
        .clipped()
        .task(id: entry?.path) {
            guard let entry, let files, let data = try? await files.pictureData(entry) else { return }
            let thumbnail = await Task.detached(priority: .utility) {
                UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 480, height: 480))
            }.value
            guard !Task.isCancelled, let thumbnail else { return }
            withAnimation(.easeOut(duration: 0.2)) { image = thumbnail }
        }
    }
}

/// The first lines of a code artifact on a dark panel; an edit's lines carry the diff's red and green bands.
private struct CodeLines {
    struct Line: Identifiable {
        let id: Int
        let number: Int
        let marker: Character
        let text: String

        var ink: Color {
            switch marker {
            case "+": Color(red: 0.49, green: 0.91, blue: 0.53)
            case "-": Color(red: 1, green: 0.54, blue: 0.5)
            default: Color(white: 0.64)
            }
        }

        var band: Color {
            switch marker {
            case "+": Color.green.opacity(0.14)
            case "-": Color.red.opacity(0.14)
            default: .clear
            }
        }
    }

    let lines: [Line]

    init?(artifact: Artifact, text: String?) {
        var result: [Line] = []
        if let diff = artifact.events.last(where: { $0.diff.map { !$0.isCreation } == true })?.diff {
            var number = 0
            for raw in diff.text.split(separator: "\n", omittingEmptySubsequences: false) {
                guard result.count < 5 else { break }
                if raw.isEmpty { continue }
                if raw.hasPrefix("---") || raw.hasPrefix("+++") || raw.hasPrefix("diff") { continue }
                if raw.hasPrefix("@@") {
                    // "@@ -12,5 +12,6 @@": the new side's first line number.
                    let plus = raw.split(separator: " ").first { $0.hasPrefix("+") }?.dropFirst().split(separator: ",").first
                    number = (plus.flatMap { Int($0) } ?? 1) - 1
                    continue
                }
                let marker = raw.first ?? " "
                if marker != "-" { number += 1 }
                result.append(Line(id: result.count, number: number, marker: marker, text: String(raw.dropFirst())))
            }
        } else if let text {
            for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(5).enumerated() {
                result.append(Line(id: index, number: index + 1, marker: " ", text: String(raw)))
            }
        }
        guard !result.isEmpty else { return nil }
        lines = result
    }

    var view: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                HStack(spacing: 6) {
                    Text("\(line.number)")
                        .foregroundStyle(Color(white: 0.55))
                        .frame(width: 12, alignment: .trailing)
                    Text(verbatim: (line.marker == "+" ? "+ " : line.marker == "-" ? "− " : "") + line.text)
                        .lineLimit(1)
                        .fadeTruncation()
                }
                .font(.system(size: 10, design: .monospaced))
                .lineSpacing(0)
                .padding(.vertical, 1.5)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(line.ink)
                .background(line.band)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.043, green: 0.043, blue: 0.047))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(white: 0.14), lineWidth: 1) }
    }
}

/// What the sheet shows while the artifacts are derived (the first opening of a chat): cards of the real layout, redacted.
private struct ArtifactsPlaceholder: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                HStack(spacing: Theme.Spacing.s) {
                    ForEach(ArtifactFilter.allCases) { option in
                        Text(option.title)
                            .font(.system(.subheadline, weight: .medium))
                            .padding(.horizontal, Theme.Spacing.m)
                            .frame(minHeight: 32)
                            .background(Theme.fill, in: .capsule)
                    }
                }
                LazyVGrid(columns: ArtifactCard.columns, spacing: Theme.Spacing.m) {
                    ForEach(0..<4, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 10) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill).frame(height: 120)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("report-q3.csv").font(.system(.subheadline, weight: .semibold))
                                Text("file · 2.4 KB").font(.system(.caption2, design: .monospaced))
                            }
                            .padding(.horizontal, 4)
                        }
                        .padding(.top, 8).padding(.horizontal, 8).padding(.bottom, 12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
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
    /// A page that shows its file as a table or a contact: that or its source, and whether a table's first column stays put.
    var source: SourceOptions?

    struct SourceOptions {
        enum Shown { case table, contact }

        var shown: Shown
        var showsSource: Binding<Bool>
    }

    @AppStorage(CSVTablePreferences.pinsFirstColumnKey) private var pinsFirstColumn = true

    var body: some View {
        if let source {
            let isTable = source.shown == .table
            Button(
                source.showsSource.wrappedValue ? (isTable ? "Show Table" : "Show Contact") : "Show Source",
                systemImage: source.showsSource.wrappedValue
                    ? (isTable ? "tablecells" : "person.crop.circle") : "chevron.left.forwardslash.chevron.right"
            ) {
                source.showsSource.wrappedValue.toggle()
            }
            .accessibilityIdentifier("artifacts.detail.source")
            if isTable, !source.showsSource.wrappedValue {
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
