import HermesCore
import Observation
import SwiftUI
import UIKit

/// A request to open the file browser: where, for which agent, and (from a chat) how to mention a file in its composer.
struct FilesLaunch: Identifiable {
    let id = UUID()
    var start: FilesStart
    /// The agent whose default folder `.profileDefault` means (`nil`: the default agent).
    var profile: String?
    /// The chat's working folder: mentions inside it are written relative to it.
    var workingFolder: String?
    /// Puts a `@file:` / `@folder:` reference into the chat's composer; `nil` outside a chat (the menu item is not offered).
    var mention: ((String) -> Void)?
    /// The composer's "Files in <project>": a tap on a file is the choice (it is mentioned and the browser closes), folders open
    /// as usual and the folder on screen can be chosen from the bar at the bottom.
    var picksMention: Bool

    init(
        start: FilesStart,
        profile: String? = nil,
        workingFolder: String? = nil,
        picksMention: Bool = false,
        mention: ((String) -> Void)? = nil
    ) {
        self.start = start
        self.profile = profile
        self.workingFolder = workingFolder
        self.picksMention = picksMention
        self.mention = mention
    }
}

/// Opens the file browser as a sheet over whatever is on screen (the chat's header menu, a project, Settings).
struct OpenFilesAction {
    var perform: @MainActor (_ launch: FilesLaunch) -> Void

    @MainActor func callAsFunction(_ launch: FilesLaunch) { perform(launch) }
}

extension EnvironmentValues {
    @Entry var openFiles = OpenFilesAction { _ in }
    /// The file browser's shared state; `nil` where the account's dashboard cannot browse files.
    @Entry var filesStore: FilesStore?
}

/// The browser's folder stack. Pushed folders and files sit on `path`; `root` is the folder the stack starts at (the start
/// folder, or an ancestor the user climbed to by tapping the path bar).
@MainActor
@Observable
final class FilesNavigator {
    enum Route: Hashable {
        case folder(String)
        case file(FileEntry)
    }

    /// `nil` while the start folder is still being resolved.
    private(set) var root: String?
    var path: [Route] = []
    var toast: ToastMessage?

    init(root: String?) {
        self.root = root
    }

    func setRoot(_ folder: String, note: String? = nil) {
        root = folder
        path = []
        if let note { toast = .info(note) }
    }

    func open(_ entry: FileEntry) {
        path.append(entry.isDirectory ? .folder(entry.path) : .file(entry))
    }

    /// The folder on screen.
    var currentFolder: String? {
        for route in path.reversed() {
            if case let .folder(folder) = route { return folder }
        }
        return root
    }

    /// A tap on a crumb: back to that folder when it is on the stack, else the browser starts again from it (an ancestor of
    /// the start folder).
    func go(to folder: String) {
        if let root, FilePaths.isSame(root, folder) {
            path = []
            return
        }
        let match = path.lastIndex { step in
            if case let .folder(candidate) = step { FilePaths.isSame(candidate, folder) } else { false }
        }
        if let index = match {
            path.removeLast(path.count - index - 1)
            return
        }
        root = folder
        path = []
    }
}

/// What every screen of one browser sheet shares.
@MainActor
final class FilesSession {
    let store: FilesStore
    let navigator: FilesNavigator
    let launch: FilesLaunch
    var dismiss: () -> Void

    init(store: FilesStore, navigator: FilesNavigator, launch: FilesLaunch, dismiss: @escaping () -> Void) {
        self.store = store
        self.navigator = navigator
        self.launch = launch
        self.dismiss = dismiss
    }

    var canMention: Bool { launch.mention != nil }

    /// A tap on a file is the choice (the composer's "Files in <project>").
    var picksMention: Bool { launch.mention != nil && launch.picksMention }

    /// The folder the browser opened on is refused by the server (gone, outside the shared root): start again at the server's
    /// own default folder and say so.
    func rootUnavailable(requested: String) {
        Task {
            guard let listing = try? await store.list(path: nil), !FilePaths.isSame(listing.path, requested) else { return }
            navigator.setRoot(
                listing.path,
                note: "\(FilePaths.name(of: requested)) isn't available here. Showing \(FilePaths.name(of: listing.path))."
            )
        }
    }

    func mention(_ entry: FileEntry) {
        let folder = launch.workingFolder.map(store.canonicalPath)
        launch.mention?(FileReference.mention(path: entry.path, isDirectory: entry.isDirectory, relativeTo: folder))
        dismiss()
    }

    /// The folder on screen is the choice.
    func mention(folder path: String) {
        let working = launch.workingFolder.map(store.canonicalPath)
        launch.mention?(FileReference.mention(path: path, isDirectory: true, relativeTo: working))
        dismiss()
    }
}

extension EnvironmentValues {
    @Entry var filesSession: FilesSession?
}
