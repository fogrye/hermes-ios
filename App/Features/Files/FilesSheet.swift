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
                    case let .file(entry): FileDetailView(entry: entry, store: store, profile: launch.profile)
                    }
                }
        }
        .environment(\.filesSession, session)
        .environment(\.filesStore, store)
        .uploadConflictDialog(store.uploads)
        .toast($navigator.toast)
        .task {
            session.dismiss = { dismiss() }
            await resolveStart()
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
        List {
            if let failure {
                ContentUnavailableView {
                    Label("Can't Open Files", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again", action: retry)
                        .accessibilityIdentifier("files.retry")
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(0..<9, id: \.self) { _ in
                    FileRowView(entry: FileRowView.placeholder)
                        .redacted(reason: .placeholder)
                        .shimmering()
                        .accessibilityHidden(true)
                }
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 36).background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done", action: close)
            }
        }
    }
}
