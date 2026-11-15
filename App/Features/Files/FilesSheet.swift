import HermesCore
import SwiftUI

/// The file browser as a sheet: its own navigation stack of folders and files over whatever opened it. Opens in the start
/// folder (known at once when the caller names it or the default folder was resolved before), otherwise after asking the
/// server for the agent's working folder.
struct FilesSheet: View {
    let launch: FilesLaunch
    let store: FilesStore

    @Environment(\.dismiss) private var dismiss
    @State private var navigator: FilesNavigator
    @State private var session: FilesSession
    @State private var startFailure: String?

    init(launch: FilesLaunch, store: FilesStore) {
        self.launch = launch
        self.store = store
        let navigator = FilesNavigator(root: store.knownStart(launch.start, profile: launch.profile))
        // A file whose folder was listed before opens in the first frame, on top of that folder.
        if case let .file(path) = launch.start, let entry = store.cachedEntry(forPath: path) {
            navigator.path = [entry.isDirectory ? .folder(entry.path) : .file(entry)]
        }
        _navigator = State(initialValue: navigator)
        _session = State(initialValue: FilesSession(store: store, navigator: navigator, launch: launch, dismiss: {}))
    }

    var body: some View {
        @Bindable var navigator = navigator
        NavigationStack(path: $navigator.path) {
            root
                .navigationDestination(for: FilesNavigator.Route.self) { route in
                    switch route {
                    case let .folder(path): FolderView(path: path, store: store, isRoot: false)
                    case let .file(entry): FileBrowserDetail(entry: entry, store: store, profile: launch.profile)
                    }
                }
        }
        .environment(\.filesSession, session)
        .environment(\.filesStore, store)
        .uploadConflictDialog(store.uploads)
        .toast($navigator.toast)
        .task {
            session.dismiss = { dismiss() }
            if case let .file(path) = launch.start {
                await showFile(at: path)
            } else {
                await resolveStart()
            }
        }
        .accessibilityIdentifier("files.sheet")
    }

    @ViewBuilder private var root: some View {
        if let folder = navigator.root {
            // A new root (the user climbed above the start folder) is a new screen, with its own model.
            FolderView(path: folder, store: store, isRoot: true)
                .id(folder)
        } else {
            StartingView(failure: startFailure, retry: { Task { await resolveStart() } }, close: { dismiss() })
        }
    }

    /// Opens the folder of `path` and the file on top of it; a file the folder does not hold says so.
    private func showFile(at path: String) async {
        guard navigator.path.isEmpty else { return }
        startFailure = nil
        do {
            let resolved = try await store.resolve(launch.start, profile: launch.profile)
            if navigator.root.map({ !FilePaths.isSame($0, resolved.folder) }) ?? true {
                navigator.setRoot(resolved.folder, note: resolved.note)
            }
            guard let entry = store.cachedEntry(forPath: path) else {
                if resolved.note == nil { navigator.toast = .info("\(FilePaths.name(of: path)) isn't in this folder.") }
                return
            }
            withTransaction(Transaction(animation: nil)) { navigator.open(entry) }
        } catch is CancellationError {
            return
        } catch {
            startFailure = FilesErrorText.describe(error)
        }
    }

    private func resolveStart() async {
        guard navigator.root == nil else { return }
        startFailure = nil
        do {
            let resolved = try await store.resolve(launch.start, profile: launch.profile)
            navigator.setRoot(resolved.folder, note: resolved.note)
        } catch is CancellationError {
            return
        } catch {
            startFailure = FilesErrorText.describe(error)
        }
    }
}

/// What the sheet shows while the start folder is being asked for: the same chrome as a folder, with placeholder rows.
private struct StartingView: View {
    let failure: String?
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        Group {
            if let failure {
                // Not a row of a list: a list's separators and insets put it off centre (a line either side that starts
                // and ends at different distances from the edges), and a row is only as tall as its content.
                ContentUnavailableView {
                    Label("Can't Open Files", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again", action: retry)
                        .accessibilityIdentifier("files.retry")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(0..<9, id: \.self) { _ in
                        FileRowView(entry: FileRowView.placeholder)
                            .redacted(reason: .placeholder)
                            .shimmering()
                            .accessibilityHidden(true)
                    }
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.ground)
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 36).background(Theme.ground)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done", action: close)
            }
        }
    }
}
