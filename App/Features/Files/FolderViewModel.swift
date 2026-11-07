import Foundation
import HermesCore
import HermesMedia
import Observation
import PhotosUI
import SwiftUI
import UIKit

/// One folder's screen: its listing (on screen in the first frame when the folder was listed before), the filter text and
/// the loading state. The sort order and the hidden-files switch live in `FilesPreferences`.
@MainActor
@Observable
final class FolderViewModel {
    /// The path the screen was opened with; the listing's own (canonical) path replaces it once known.
    let requestedPath: String
    private(set) var listing: FileListing?
    private(set) var loadState: LoadState
    /// Why the last load failed when the server itself refused (the folder is gone, outside the root, unreadable).
    private(set) var refusal: FilesError?
    var query = ""
    var toast: ToastMessage?
    /// A new folder is being named.
    var isNamingFolder = false
    var newFolderName = ""

    @ObservationIgnored private let store: FilesStore
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let staleAfter: TimeInterval
    @ObservationIgnored private var lastLoadedAt: Date?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(path: String, store: FilesStore, now: @escaping () -> Date = Date.init, staleAfter: TimeInterval = 15) {
        requestedPath = path
        self.store = store
        self.now = now
        self.staleAfter = staleAfter
        let cached = store.cachedListing(path)
        listing = cached
        loadState = cached == nil ? .idle : .loaded
    }

    var path: String { listing?.path ?? requestedPath }
    var hasLoaded: Bool { listing != nil }

    /// The navigation title: the folder's name.
    var title: String { FilePaths.name(of: path) }

    var entries: [FileEntry] { listing?.entries ?? [] }

    /// What the list shows: hidden items left out unless asked for, the filter applied, sorted.
    var visibleEntries: [FileEntry] {
        let preferences = store.preferences
        return entries.presented(
            key: preferences.sortKey, reversed: preferences.isReversed, showsHidden: preferences.showsHidden, query: query
        )
    }

    var isFiltering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Items the "Show Hidden" switch would add.
    var hiddenCount: Int { entries.filter(\.isHidden).count }

    /// The names the folder has now (an upload checks its collisions against them).
    var names: [String] { entries.map(\.name) }

    // MARK: Loading

    /// Lists the folder. A load already in flight is joined.
    func load() async {
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await fetch()
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    /// For the screen's appearance: what is shown stays and is refreshed silently when it is older than `staleAfter`.
    func revalidate() async {
        if hasLoaded, let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < staleAfter { return }
        await load()
    }

    /// Pull to refresh: a failure is said, not hidden.
    func refresh() async {
        await load()
        if case let .failed(message) = loadState, hasLoaded { toast = .error(message) }
    }

    private func fetch() async {
        if listing == nil { loadState = .loading }
        do {
            let fresh = try await store.list(path: requestedPath)
            if fresh != listing { listing = fresh }
            lastLoadedAt = now()
            refusal = nil
            loadState = .loaded
        } catch is CancellationError {
            if listing == nil { loadState = .idle }
        } catch {
            refusal = (error as? FilesError).flatMap { FilesStore.isFolderUnavailable($0) ? $0 : nil }
            loadState = .failed(FilesErrorText.describe(error))
        }
    }

    // MARK: New folder

    func beginNewFolder() {
        newFolderName = ""
        isNamingFolder = true
    }

    /// Why `name` cannot be a new folder here; `nil` when it can.
    func problem(withFolderName name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Enter a name." }
        if trimmed.contains("/") { return "A name can't contain “/”." }
        if trimmed == "." || trimmed == ".." { return "That name isn't allowed." }
        if names.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) { return "“\(trimmed)” already exists here." }
        return nil
    }

    var canCreateFolder: Bool { problem(withFolderName: newFolderName) == nil }

    /// Makes the folder named in `newFolderName`; returns it so the screen can open it.
    @discardableResult
    func createFolder() async -> FileEntry? {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        if let problem = problem(withFolderName: name) {
            toast = .error(problem)
            return nil
        }
        do {
            let entry = try await store.makeFolder(named: name, in: path)
            await load()
            return entry
        } catch {
            toast = .error(FilesErrorText.describe(error))
            return nil
        }
    }

    // MARK: Upload

    /// Queues staged files for this folder (the folder's names are checked for collisions).
    func enqueue(_ staged: [StagedUpload]) {
        guard !staged.isEmpty else { return }
        store.uploads.enqueue(staged, into: path, existingNames: names)
    }

    /// Photos and videos picked from the library, uploaded as the original files.
    func stage(photos: [PhotosPickerItem]) async {
        var staged: [StagedUpload] = []
        for item in photos {
            do {
                staged.append(try await UploadStaging.stage(item))
            } catch is CancellationError {
                return
            } catch {
                toast = .error(FilesErrorText.describe(error))
            }
        }
        enqueue(staged)
    }

    /// Files picked in the document picker.
    func stage(files urls: [URL]) async {
        let results = await Self.stageCopies(of: urls)
        var staged: [StagedUpload] = []
        for result in results {
            switch result {
            case let .success(file): staged.append(file)
            case let .failure(error): toast = .error(FilesErrorText.describe(error))
            }
        }
        enqueue(staged)
    }

    /// A camera capture.
    func stage(image: UIImage) {
        do {
            enqueue([try UploadStaging.stage(image: image)])
        } catch {
            toast = .error(FilesErrorText.describe(error))
        }
    }

    /// Copying a large file is not main-thread work.
    @concurrent
    private static func stageCopies(of urls: [URL]) async -> [Result<StagedUpload, any Error>] {
        urls.map { url in Result { try UploadStaging.stage(fileURL: url) } }
    }
}
