import HermesCore
import HermesMedia
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One folder of the file browser: the path bar, the rows (sorted, filtered), pull to refresh, the menus for sorting, new
/// folder and upload. Opens in its first frame with the listing the store already has, if any.
struct FolderView: View {
    @State private var model: FolderViewModel
    let isRoot: Bool

    @Environment(\.filesSession) private var session
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showsPhotoPicker = false
    @State private var showsFileImporter = false
    @State private var showsCamera = false

    init(path: String, store: FilesStore, isRoot: Bool) {
        _model = State(initialValue: FolderViewModel(path: path, store: store))
        self.isRoot = isRoot
    }

    private var store: FilesStore? { session?.store }

    /// A phone on its side: the rows get the height. The filter folds into a search button in the bar, the path moves into
    /// the bar as its title, and the rows are as tall as their two lines.
    private var isCompact: Bool { verticalSizeClass == .compact }

    var body: some View {
        content
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) { pathBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .searchable(text: $model.query, placement: .toolbar, prompt: "Filter this folder")
            .searchToolbarBehavior(isCompact ? .minimize : .automatic)
            .toolbar { toolbar }
            .task { await model.revalidate() }
            .refreshable { await model.refresh() }
            .onChange(of: store?.changeCount(of: model.path) ?? 0) { Task { await model.load() } }
            .onChange(of: model.refusal) { _, refusal in
                if isRoot, refusal != nil { session?.rootUnavailable(requested: model.requestedPath) }
            }
            .toast($model.toast)
            .photosPicker(
                isPresented: $showsPhotoPicker, selection: $photoItems, maxSelectionCount: 20, matching: .any(of: [.images, .videos])
            )
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { await model.stage(photos: items) }
            }
            .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case let .success(urls) = result { Task { await model.stage(files: urls) } }
            }
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker { image in model.stage(image: image) }.ignoresSafeArea()
            }
            .alert("New Folder", isPresented: $model.isNamingFolder) {
                TextField("Name", text: $model.newFolderName)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) {}
                Button("Create") { Task { await create() } }
                    .disabled(!model.canCreateFolder)
            } message: {
                Text("In \(model.title).")
            }
            .accessibilityIdentifier("files.folder")
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        let visible = model.visibleEntries
        List {
            if !model.hasLoaded {
                if case let .failed(message) = model.loadState {
                    Section { failure(message).listRowBackground(Color.clear).listRowSeparator(.hidden) }
                } else {
                    ForEach(0..<9, id: \.self) { _ in
                        FileRowView(entry: FileRowView.placeholder)
                            .redacted(reason: .placeholder)
                            .shimmering()
                            .accessibilityHidden(true)
                    }
                    .listRowInsets(rowInsets)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            } else if visible.isEmpty {
                Section { emptyState.listRowBackground(Color.clear).listRowSeparator(.hidden) }
            } else {
                ForEach(visible) { entry in row(entry) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
    }

    private func row(_ entry: FileEntry) -> some View {
        Button { open(entry) } label: {
            FileRowView(entry: entry, download: store?.downloads[entry.path])
        }
        .buttonStyle(.plain)
        .contextMenu { FileMenu(entry: entry, actions: actions, session: session) }
        .accessibilityIdentifier(entry.isDirectory ? "files.row.folder" : "files.row.file")
        .accessibilityLabel(entry.name)
        .listRowInsets(rowInsets)
        .listRowBackground(Color.clear)
    }

    /// A phone on its side: rows hug their two lines, so a screen of them is six or seven, not four.
    private var rowInsets: EdgeInsets { isCompact ? FileRowView.compactInsets : FileRowView.insets }

    @ViewBuilder private var emptyState: some View {
        if model.isFiltering {
            ContentUnavailableView.search(text: model.query)
        } else if model.hiddenCount > 0 {
            ContentUnavailableView {
                Label("Only Hidden Items", systemImage: "eye.slash")
            } description: {
                Text("This folder has \(model.hiddenCount) hidden item\(model.hiddenCount == 1 ? "" : "s").")
            } actions: {
                Button("Show Hidden Items") { store?.preferences.showsHidden = true }
            }
        } else {
            EmptyStateView(
                symbol: "folder", title: "Empty folder",
                message: "Nothing here yet. Upload files or make a folder.",
                primary: .init(title: "Upload", identifier: "files.empty.upload") { showsFileImporter = true },
                secondary: .init(title: "New Folder…", identifier: "files.empty.folder") { model.beginNewFolder() }
            )
            .accessibilityIdentifier("files.empty")
        }
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Can't Open Folder", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { Task { await model.load() } }
                .accessibilityIdentifier("files.retry")
        }
    }

    // MARK: Chrome

    @ViewBuilder private var pathBar: some View {
        if let store, !isCompact {
            PathBar(path: model.path, top: store.policy.topFolder) { session?.navigator.go(to: $0) }
        }
    }

    @ViewBuilder private var uploadBar: some View {
        if let store {
            UploadBar(center: store.uploads, folder: model.path)
        }
    }

    /// The composer's "Files in <project>": the folder on screen can be the choice too.
    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 0) {
            uploadBar
        }
    }

    /// The folder's name over "N items" in mono (a placeholder line of the same height until the folder is listed).
    private var titleView: some View {
        VStack(spacing: 1) {
            Text(model.title)
                .font(.system(.body, weight: .semibold))
                .lineLimit(1)
                .fadeMiddleTruncation()
            let count = model.visibleEntries.count
            Text(model.hasLoaded ? (count == 1 ? "1 item" : "\(count) items") : " ")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Theme.ink3)
                .accessibilityIdentifier("files.count")
        }
        .accessibilityElement(children: .combine)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if isRoot {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done") { session?.dismiss() }
                    .accessibilityIdentifier("files.done")
            }
        }
        if isCompact, let store {
            ToolbarItem(placement: .principal) {
                PathBar(path: model.path, top: store.policy.topFolder, isInline: true) { session?.navigator.go(to: $0) }
            }
        } else {
            ToolbarItem(placement: .principal) { titleView }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let store {
                SortMenu(preferences: store.preferences)
            }
            Menu {
                Button("New Folder…", systemImage: "folder.badge.plus") { model.beginNewFolder() }
                    .accessibilityIdentifier("files.new.folder")
                Divider()
                Button("Photo Library", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
                    .accessibilityIdentifier("files.upload.photos")
                Button("Choose Files…", systemImage: "doc.badge.plus") { showsFileImporter = true }
                    .accessibilityIdentifier("files.upload.files")
                if CameraPicker.isAvailable {
                    Button("Take Photo", systemImage: "camera") { showsCamera = true }
                        .accessibilityIdentifier("files.upload.camera")
                }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add")
            .accessibilityIdentifier("files.add")
        }
        if !isCompact {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
        }
        if session?.canMention == true {
            ToolbarSpacer(.fixed, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button {
                    session?.mention(folder: model.path)
                } label: {
                    Image(systemName: "at")
                }
                .accessibilityLabel("Mention this folder in chat")
                .accessibilityIdentifier("files.mention.folder")
            }
        }
        if isCompact {
            // The search button goes up with the other buttons: left to itself it floats over the rows at the bottom.
            DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
        }
    }

    // MARK: Actions

    private var actions: FileActions? {
        store.map { store in FileActions(store: store) { model.toast = .error($0) } }
    }

    private func open(_ entry: FileEntry) {
        guard let session else { return }
        if session.picksMention, !entry.isDirectory {
            session.mention(entry)
            return
        }
        session.navigator.open(entry)
    }

    private func create() async {
        if let entry = await model.createFolder() { session?.navigator.open(entry) }
    }
}

/// The sort order, the order's direction and the hidden-files switch.
private struct SortMenu: View {
    @Bindable var preferences: FilesPreferences

    var body: some View {
        Menu {
            Section("Sort By") {
                ForEach(FileSortKey.allCases) { key in
                    Button { preferences.choose(key) } label: {
                        if preferences.sortKey == key {
                            Label(
                                "\(key.title) · \(preferences.isReversed ? key.reversedOrderText : key.naturalOrderText)",
                                systemImage: preferences.isReversed ? "chevron.down" : "chevron.up"
                            )
                        } else {
                            Text(key.title)
                        }
                    }
                    .accessibilityIdentifier("files.sort.\(key.rawValue)")
                }
            }
            Toggle(isOn: $preferences.showsHidden) {
                Label("Show Hidden Items", systemImage: "eye")
            }
            .accessibilityIdentifier("files.hidden")
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Sort and filter")
        .accessibilityIdentifier("files.sort")
    }
}

/// The menu of a row (long press) and of a file's screen.
struct FileMenu: View {
    let entry: FileEntry
    let actions: FileActions?
    let session: FilesSession?

    var body: some View {
        if entry.isDirectory {
            Button("Open", systemImage: "folder") { session?.navigator.open(entry) }
        } else if entry.kind.preview != .none, !entry.isBrokenLink {
            Button("Share", systemImage: "square.and.arrow.up") { Task { await actions?.share(entry) } }
            Button("Save to Files", systemImage: "folder.badge.plus") { Task { await actions?.saveToFiles(entry) } }
        }
        Button("Copy Path", systemImage: "doc.on.doc") { actions?.copyPath(entry) }
        if session?.canMention == true {
            Button("Mention in Chat", systemImage: "at") { session?.mention(entry) }
                .accessibilityIdentifier("files.mention")
        }
    }
}
