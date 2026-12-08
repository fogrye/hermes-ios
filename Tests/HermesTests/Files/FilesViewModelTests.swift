import Foundation
import HermesCore
import HermesMedia
import Testing

@testable import Hermes

private let tree = "/srv/files"

@MainActor
private func makeStore(_ fake: FakeFiles = FakeFiles(), defaults: UserDefaults = TestDefaults.make()) -> (FilesStore, FakeFiles) {
    (FilesStore(service: fake, server: "https://test.example", defaults: defaults), fake)
}

private func staged(_ name: String, bytes: Int = 10) throws -> StagedUpload {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("files-vm-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data(count: bytes).write(to: url)
    return StagedUpload(url: url, filename: name, size: Int64(bytes))
}

@Suite("Files – sorting and filtering")
struct FileSortTests {
    private func entry(_ name: String, dir: Bool = false, size: Int64? = 1, at seconds: Double? = 0) -> FileEntry {
        FileEntry(name: name, path: "/x/\(name)", isDirectory: dir, size: dir ? nil : size, modified: seconds.map(Date.init(timeIntervalSince1970:)))
    }

    @Test("folders come first whatever the key, names sort the way people read them")
    func foldersFirst() {
        let entries = [entry("b.txt"), entry("Zeta", dir: true), entry("a10.txt"), entry("a2.txt"), entry("alpha", dir: true)]
        let names = entries.presented(key: .name, reversed: false, showsHidden: true, query: "").map(\.name)
        #expect(names == ["alpha", "Zeta", "a2.txt", "a10.txt", "b.txt"])
        let reversed = entries.presented(key: .name, reversed: true, showsHidden: true, query: "").map(\.name)
        #expect(reversed == ["Zeta", "alpha", "b.txt", "a10.txt", "a2.txt"])
    }

    @Test("date puts the newest first and a missing date last; size puts the largest first")
    func dateAndSize() {
        let entries = [entry("old", size: 5, at: 10), entry("new", size: 1, at: 99), entry("undated", size: 9, at: nil)]
        #expect(entries.presented(key: .modified, reversed: false, showsHidden: true, query: "").map(\.name) == ["new", "old", "undated"])
        #expect(entries.presented(key: .size, reversed: false, showsHidden: true, query: "").map(\.name) == ["undated", "old", "new"])
        #expect(entries.presented(key: .size, reversed: true, showsHidden: true, query: "").map(\.name) == ["new", "old", "undated"])
    }

    @Test("hidden items stay out unless asked for; the filter wants every word, ignoring case and accents")
    func hiddenAndFilter() {
        let entries = [entry(".git", dir: true), entry("node_modules", dir: true), entry("Résumé final.pdf"), entry("notes.txt")]
        let visible = entries.presented(key: .name, reversed: false, showsHidden: false, query: "")
        #expect(visible.map(\.name) == ["notes.txt", "Résumé final.pdf"])
        #expect(entries.presented(key: .name, reversed: false, showsHidden: true, query: "").count == 4)
        let found = entries.presented(key: .name, reversed: false, showsHidden: false, query: "resume FINAL")
        #expect(found.map(\.name) == ["Résumé final.pdf"])
        #expect(entries.presented(key: .name, reversed: false, showsHidden: false, query: "resume nothing").isEmpty)
    }

    @MainActor
    @Test("choosing the chosen key turns its order around; another key starts natural; the choice is remembered")
    func preferences() {
        let defaults = TestDefaults.make()
        let preferences = FilesPreferences(defaults: defaults)
        preferences.choose(.name)
        #expect(preferences.isReversed)
        preferences.choose(.size)
        #expect(preferences.sortKey == .size && !preferences.isReversed)
        preferences.showsHidden = true
        let again = FilesPreferences(defaults: defaults)
        #expect(again.sortKey == .size)
        #expect(again.showsHidden)
    }
}

@MainActor
@Suite("Files – store")
struct FilesStoreTests {
    @Test("a revisited folder is on screen in the first frame, from the store's cache")
    func firstPaintFromCache() async throws {
        let (store, fake) = makeStore()
        fake.seed("/", ["a.txt", "docs/"])
        let first = FolderViewModel(path: "/", store: store)
        #expect(!first.hasLoaded && first.loadState == .idle)
        await first.load()
        #expect(first.entries.map(\.name) == ["a.txt", "docs"])
        let again = FolderViewModel(path: "/", store: store)
        #expect(again.hasLoaded, "the second screen has the listing before any request")
        #expect(again.loadState == .loaded)
        #expect(again.entries.count == 2)
    }

    @Test("a folder the server resolved to another name is found under the name it was asked for")
    func aliasedPath() async throws {
        let (store, fake) = makeStore()
        fake.seed("/private/tmp/x", ["f"])
        fake.update { $0.resolved["/tmp/x"] = "/private/tmp/x" }
        try await store.list(path: "/tmp/x")
        #expect(store.cachedListing("/tmp/x")?.path == "/private/tmp/x")
        #expect(store.canonicalPath("/tmp/x") == "/private/tmp/x")
    }

    @Test("the server's policy is remembered per server for the next launch")
    func policyPersists() async throws {
        let defaults = TestDefaults.make()
        let (store, fake) = makeStore(defaults: defaults)
        fake.seed(tree, ["a"])
        fake.update { $0.policy = FilesPolicy(lockedRoot: tree, canChangePath: false) }
        #expect(store.policy == .open)
        try await store.list(path: tree)
        #expect(store.policy.lockedRoot == tree)
        let next = FilesStore(service: FakeFiles(), server: "https://test.example", defaults: defaults)
        #expect(next.policy == FilesPolicy(lockedRoot: tree, canChangePath: false), "the path bar starts at the root in the first frame")
        let other = FilesStore(service: FakeFiles(), server: "https://other.example", defaults: defaults)
        #expect(other.policy == .open)
    }

    @Test("the cache is bounded: the oldest listing goes first")
    func boundedCache() async throws {
        let fake = FakeFiles()
        let store = FilesStore(service: fake, server: "s", defaults: TestDefaults.make(), cacheLimit: 2)
        for name in ["/a", "/b", "/c"] { fake.seed(name, []) }
        for name in ["/a", "/b", "/c"] { try await store.list(path: name) }
        #expect(store.cachedListing("/a") == nil)
        #expect(store.cachedListing("/b") != nil && store.cachedListing("/c") != nil)
    }

    @Test("the default folder is asked for the agent, clamped to the managed root, and remembered")
    func profileDefault() async throws {
        let (store, fake) = makeStore()
        fake.seed(tree, ["a"])
        fake.seed("/home/me/work", ["w"])
        fake.update { $0.defaultDirectory = "/home/me/work" }
        let open = try await store.resolve(.profileDefault, profile: "scout")
        #expect(open == FilesStore.ResolvedStart(folder: "/home/me/work", note: nil))
        #expect(fake.calls.contains("default-cwd scout"))
        #expect(store.knownStart(.profileDefault, profile: "scout") == "/home/me/work")
        #expect(store.knownStart(.profileDefault, profile: nil) == nil)

        // A hosted install keeps agents' folders outside its root: the browser opens at the root, without a note.
        let (locked, lockedFake) = makeStore()
        lockedFake.seed(tree, ["a"])
        lockedFake.update {
            $0.policy = FilesPolicy(lockedRoot: tree, canChangePath: false)
            $0.defaultDirectory = "/home/me/work"
        }
        _ = try await locked.list(path: nil)
        let hosted = try await locked.resolve(.profileDefault, profile: nil)
        #expect(hosted == FilesStore.ResolvedStart(folder: tree, note: nil))
        #expect(!lockedFake.calls.contains("list /home/me/work"), "a folder outside the root is not even asked for")
    }

    @Test("a chat folder the server refuses falls back to the default folder with a note; a network failure is not swallowed")
    func folderFallback() async throws {
        let (store, fake) = makeStore()
        fake.seed(tree, ["a"])
        fake.update {
            $0.policy = FilesPolicy(lockedRoot: tree, canChangePath: false)
            $0.errorsByPath["/gone/project"] = FilesError.outsideRoot
        }
        let resolved = try await store.resolve(.folder("/gone/project"), profile: nil)
        #expect(resolved.folder == tree)
        #expect(resolved.note == "project isn't available here. Showing files.")
        fake.update { $0.listError = DashboardError.unreachable("offline") }
        await #expect(throws: DashboardError.unreachable("offline")) { _ = try await store.resolve(.folder(tree), profile: nil) }
    }

    @Test("a download is joined by a second ask, reports progress to the row, and clears when done")
    func downloads() async throws {
        let (store, fake) = makeStore()
        let gate = AsyncGate()
        fake.update { $0.downloadGate = gate }
        let entry = FileEntry(name: "a.pdf", path: "/x/a.pdf", isDirectory: false, size: 10)
        async let first = store.download(entry)
        async let second = store.download(entry)
        while gate.waiterCount < 1 { await Task.yield() }
        #expect(store.isDownloading(entry.path))
        gate.open()
        let urls = try await [first, second]
        #expect(urls[0] == urls[1])
        #expect(fake.calls(prefix: "download").count == 1)
        #expect(!store.isDownloading(entry.path))
        #expect(try Data(contentsOf: urls[0]) == Data("downloaded".utf8))
        try? FileManager.default.removeItem(at: urls[0].deletingLastPathComponent())
    }

    @Test("cancelling a download stops it and the row clears")
    func cancelledDownload() async throws {
        let (store, fake) = makeStore()
        let gate = AsyncGate()
        fake.update { $0.downloadGate = gate }
        let entry = FileEntry(name: "a.pdf", path: "/x/a.pdf", isDirectory: false, size: 10)
        let task = Task { try await store.download(entry) }
        while gate.waiterCount < 1 { await Task.yield() }
        store.cancelDownload(entry.path)
        gate.open()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!store.isDownloading(entry.path))
    }

    @Test("a download that was cancelled is not joined: the next ask starts a new one and the row stays until it is done")
    func cancelledDownloadIsNotJoined() async throws {
        let (store, fake) = makeStore()
        let gate = AsyncGate()
        fake.update { $0.downloadGate = gate }
        let entry = FileEntry(name: "a.pdf", path: "/x/a.pdf", isDirectory: false, size: 10)
        let first = Task { try await store.download(entry) }
        while gate.waiterCount < 1 { await Task.yield() }
        store.cancelDownload(entry.path)
        let second = Task { try await store.download(entry) }
        while fake.calls(prefix: "download").count < 2 { await Task.yield() }
        gate.open()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        let url = try await second.value
        #expect(fake.calls(prefix: "download").count == 2)
        #expect(try Data(contentsOf: url) == Data("downloaded".utf8))
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test("a kept file reopens only while the host's file is unchanged, and never without a modification time")
    func keptFiles() throws {
        let (store, _) = makeStore()
        let modified = Date(timeIntervalSince1970: 1_000)
        let entry = FileEntry(name: "a.pdf", path: "/x/a.pdf", isDirectory: false, size: 10, modified: modified)
        func staged() throws -> URL {
            let directory = FileStaging.makeDirectory()
            let url = directory.appendingPathComponent("a.pdf")
            try Data("pdf".utf8).write(to: url)
            return url
        }
        let kept = store.keep(try staged(), for: entry)
        #expect(store.keptFile(for: entry) == kept)
        var changed = entry
        changed.modified = Date(timeIntervalSince1970: 2_000)
        #expect(store.keptFile(for: changed) == nil)
        var undated = entry
        undated.modified = nil
        let loose = try staged()
        #expect(store.keep(loose, for: undated) == loose)
        #expect(store.keptFile(for: undated) == nil)
        store.stop()
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        try? FileManager.default.removeItem(at: loose.deletingLastPathComponent())
    }
}

@MainActor
@Suite("Files – folder screen")
struct FolderViewModelTests {
    @Test("loading lists the folder; the title is its name; entries are filtered by the query")
    func loading() async {
        let (store, fake) = makeStore()
        fake.seed("/work/app", ["main.swift", "notes.md", ".hidden", "src/"])
        let model = FolderViewModel(path: "/work/app", store: store)
        #expect(model.title == "app")
        await model.load()
        #expect(model.visibleEntries.map(\.name) == ["src", "main.swift", "notes.md"], "the dot-file is hidden by default")
        #expect(model.hiddenCount == 1)
        model.query = "NOTES"
        #expect(model.visibleEntries.map(\.name) == ["notes.md"])
        #expect(model.isFiltering)
        store.preferences.showsHidden = true
        model.query = ""
        #expect(model.visibleEntries.count == 4)
    }

    @Test("a refresh younger than the staleness window asks nothing; an older one lists again silently")
    func revalidation() async {
        let (store, fake) = makeStore()
        fake.seed("/a", ["x"])
        var now = Date(timeIntervalSince1970: 1_000)
        let model = FolderViewModel(path: "/a", store: store, now: { now }, staleAfter: 15)
        await model.revalidate()
        now += 5
        await model.revalidate()
        #expect(fake.calls(prefix: "list").count == 1)
        now += 20
        await model.revalidate()
        #expect(fake.calls(prefix: "list").count == 2)
        #expect(model.loadState == .loaded)
    }

    @Test("a failed first load says why and offers a retry; a failed refresh behind data is a toast, not an empty screen")
    func failures() async {
        let (store, fake) = makeStore()
        fake.seed("/a", ["x"])
        fake.update { $0.listError = FilesError.denied(nil) }
        let model = FolderViewModel(path: "/a", store: store)
        await model.load()
        #expect(model.loadState == .failed("Hermes won't let you open that."))
        #expect(model.refusal == .denied(nil))
        #expect(!model.hasLoaded)
        fake.update { $0.listError = nil }
        await model.load()
        #expect(model.hasLoaded && model.refusal == nil)
        fake.update { $0.listError = DashboardError.unreachable("x") }
        await model.refresh()
        #expect(model.hasLoaded, "what was shown stays")
        #expect(model.toast?.text == "Hermes can't be reached.")
    }

    @Test("a new folder is checked against the names already there, made, and opened by the caller")
    func newFolder() async {
        let (store, fake) = makeStore()
        fake.seed("/a", ["Docs/", "x.txt"])
        let model = FolderViewModel(path: "/a", store: store)
        await model.load()
        #expect(model.problem(withFolderName: "") == "Enter a name.")
        #expect(model.problem(withFolderName: "a/b") == "A name can't contain “/”.")
        #expect(model.problem(withFolderName: "docs") == "“docs” already exists here.")
        #expect(model.problem(withFolderName: "..") == "That name isn't allowed.")
        model.newFolderName = "  New stuff "
        #expect(model.canCreateFolder)
        let entry = await model.createFolder()
        #expect(entry?.path == "/a/New stuff")
        #expect(fake.calls.contains("mkdir /a/New stuff"))
        #expect(model.entries.map(\.name).contains("New stuff"), "the screen lists again after the change")
    }

    @Test("an upload landing in a folder makes its screen reload (the change counter moves)")
    func uploadsInvalidate() async throws {
        let (store, fake) = makeStore()
        fake.seed("/a", ["x"])
        let model = FolderViewModel(path: "/a", store: store)
        await model.load()
        let before = store.changeCount(of: "/a")
        model.enqueue([try staged("up.txt")])
        await store.uploads.waitUntilIdle()
        #expect(store.changeCount(of: "/a") == before + 1)
        #expect(fake.state.withLock { $0.uploaded.map(\.path) } == ["/a/up.txt"])
    }
}

@MainActor
@Suite("Files – uploads")
struct UploadCenterTests {
    private func center(_ fake: FakeFiles) -> UploadCenter { UploadCenter(service: fake) }

    @Test("files go one at a time, in order, to the folder; finished ones leave the queue")
    func sequential() async throws {
        let fake = FakeFiles()
        fake.seed("/in", [])
        let center = center(fake)
        center.enqueue([try staged("1.txt"), try staged("2.txt")], into: "/in", existingNames: [])
        await center.waitUntilIdle()
        #expect(fake.calls(prefix: "upload") == ["upload /in/1.txt overwrite=false", "upload /in/2.txt overwrite=false"])
        #expect(center.jobs.isEmpty)
    }

    @Test("a name the folder has asks first, with nothing sent; Keep Both numbers the new file, Replace overwrites, Skip drops it")
    func conflicts() async throws {
        let fake = FakeFiles()
        fake.seed("/in", ["a.txt", "b.txt", "c.txt"])
        let center = center(fake)
        center.enqueue(
            [try staged("A.txt"), try staged("b.txt"), try staged("c.txt")], into: "/in", existingNames: ["a.txt", "b.txt", "c.txt"]
        )
        await center.waitUntilIdle()
        #expect(fake.calls(prefix: "upload").isEmpty, "every one of them collides")
        #expect(center.jobs.count == 3)
        let first = try #require(center.pendingConflict)
        center.decide(.keepBoth, for: first.id)
        let second = try #require(center.pendingConflict)
        center.decide(.replace, for: second.id)
        let third = try #require(center.pendingConflict)
        center.decide(.skip, for: third.id)
        await center.waitUntilIdle()
        #expect(center.pendingConflict == nil)
        #expect(fake.calls(prefix: "upload").sorted() == ["upload /in/A 2.txt overwrite=false", "upload /in/b.txt overwrite=true"])
        #expect(center.jobs.isEmpty)
    }

    @Test("a collision the folder listing did not know of (the server says exists) becomes a question, not a failure")
    func lateConflict() async throws {
        let fake = FakeFiles()
        fake.seed("/in", ["a.txt"])
        let center = center(fake)
        center.enqueue([try staged("a.txt")], into: "/in", existingNames: [])
        await center.waitUntilIdle()
        #expect(center.pendingConflict?.name == "a.txt")
        #expect(fake.calls(prefix: "upload").count == 1)
    }

    @Test("a failure stays in view with its reason until retried or dismissed; Retry sends it again")
    func failureAndRetry() async throws {
        let fake = FakeFiles()
        fake.seed("/in", [])
        fake.update { $0.uploadErrors["big.bin"] = FilesError.tooLarge }
        let center = center(fake)
        center.enqueue([try staged("big.bin"), try staged("ok.txt")], into: "/in", existingNames: [])
        await center.waitUntilIdle()
        let failed = try #require(center.jobs.first)
        #expect(center.jobs.count == 1, "the one that went up left the queue, the failure stays")
        #expect(failed.state == .failed("That file is larger than the 100 MB the server allows."))
        fake.update { $0.uploadErrors = [:] }
        center.retry(failed.id)
        await center.waitUntilIdle()
        #expect(center.jobs.isEmpty)
        #expect(fake.state.withLock { $0.uploaded.map(\.path) }.sorted() == ["/in/big.bin", "/in/ok.txt"])
    }

    @Test("dismissing failures clears them from the folder's bar")
    func dismiss() async throws {
        let fake = FakeFiles()
        fake.update { $0.uploadErrors["x.txt"] = FilesError.denied(nil) }
        let center = center(fake)
        center.enqueue([try staged("x.txt")], into: "/in", existingNames: [])
        await center.waitUntilIdle()
        #expect(center.jobs(in: "/in").count == 1)
        center.dismissFailures(in: "/in")
        #expect(center.jobs.isEmpty)
    }

    @Test("cancelling the upload in flight stops it and removes it; one still waiting is dropped without being sent")
    func cancellation() async throws {
        let fake = FakeFiles()
        fake.seed("/in", [])
        let gate = AsyncGate()
        fake.update { $0.uploadGate = gate }
        let center = center(fake)
        let file = try staged("slow.bin")
        center.enqueue([file, try staged("later.bin")], into: "/in", existingNames: [])
        while gate.waiterCount < 1 { await Task.yield() }
        guard case .uploading = center.jobs[0].state else { Issue.record("the first upload should be running"); return }
        center.cancelAll(in: "/in")
        gate.open()
        await center.waitUntilIdle()
        #expect(center.jobs.isEmpty)
        #expect(fake.state.withLock { $0.uploaded.isEmpty })
        #expect(fake.calls(prefix: "upload").count == 1, "the second one was never sent")
        #expect(!FileManager.default.fileExists(atPath: file.url.path), "the staged copy is deleted")
    }
}

@MainActor
@Suite("Files – preview and navigation")
struct FilePreviewModelTests {
    private func text(_ body: String, truncated: Bool = false, binary: Bool = false, size: Int64? = nil) -> FileText {
        FileText(path: "/x", text: body, byteSize: size ?? Int64(body.utf8.count), isBinary: binary, isTruncated: truncated)
    }

    @Test("Markdown loads as rendered blocks and switches to source and back")
    func markdown() async throws {
        let fake = FakeFiles()
        fake.update { $0.texts["/x/README.md"] = text("# Title\n\nbody") }
        let entry = FileEntry(name: "README.md", path: "/x/README.md", isDirectory: false)
        let model = FilePreviewModel(entry: entry, service: fake, profile: nil)
        await model.load()
        guard case .markdown? = model.document?.body else { Issue.record("expected rendered blocks"); return }
        await model.setShowsSource(true)
        guard case let .code(language, lines)? = model.document?.body else { Issue.record("expected source"); return }
        #expect(language == "markdown")
        #expect(lines.lineCount == 3)
        await model.setShowsSource(false)
        guard case .markdown? = model.document?.body else { Issue.record("expected rendered blocks again"); return }
        #expect(fake.calls(prefix: "read-text").count == 1, "switching never asks the server again")
    }

    @Test("source is highlighted by its language, prose stays plain")
    func kinds() async {
        let fake = FakeFiles()
        fake.update {
            $0.texts["/x/a.swift"] = text("let x = 1\n")
            $0.texts["/x/a.txt"] = text("hello\n")
        }
        let code = FilePreviewModel(entry: FileEntry(name: "a.swift", path: "/x/a.swift", isDirectory: false), service: fake, profile: nil)
        await code.load()
        guard case let .code(language, _)? = code.document?.body else { Issue.record("expected code"); return }
        #expect(language == "swift")
        let plain = FilePreviewModel(entry: FileEntry(name: "a.txt", path: "/x/a.txt", isDirectory: false), service: fake, profile: nil)
        await plain.load()
        guard case .plain? = plain.document?.body else { Issue.record("expected plain text"); return }
    }

    @Test("a file the server says is binary, and a kind that is known not to be text, offer download only")
    func binary() async {
        let fake = FakeFiles()
        fake.update { $0.texts["/x/blob.weird"] = text("\u{0}\u{0}", binary: true) }
        let blob = FileEntry(name: "blob.weird", path: "/x/blob.weird", isDirectory: false)
        let probed = FilePreviewModel(entry: blob, service: fake, profile: nil)
        await probed.load()
        guard case .binary = probed.content else { Issue.record("expected the binary card"); return }
        let archive = FilePreviewModel(entry: FileEntry(name: "a.zip", path: "/x/a.zip", isDirectory: false), service: fake, profile: nil)
        await archive.load()
        guard case .binary = archive.content else { Issue.record("expected the binary card"); return }
        #expect(fake.calls(prefix: "read-text") == ["read-text /x/blob.weird"], "a zip is never read as text")
    }

    @Test("text cut at the server's cap says so and keeps the real size")
    func truncated() async {
        let fake = FakeFiles()
        fake.update { $0.texts["/x/big.log"] = text("line\n", truncated: true, size: 1_488_890) }
        let model = FilePreviewModel(entry: FileEntry(name: "big.log", path: "/x/big.log", isDirectory: false), service: fake, profile: nil)
        await model.load()
        #expect(model.document?.isTruncated == true)
        #expect(model.document?.byteSize == 1_488_890)
    }

    @Test("a refused or missing file fails with the reason, and a retry can succeed")
    func failure() async {
        let fake = FakeFiles()
        fake.update { $0.errorsByPath["/x/a.txt"] = FilesError.denied("no") }
        let model = FilePreviewModel(entry: FileEntry(name: "a.txt", path: "/x/a.txt", isDirectory: false), service: fake, profile: nil)
        await model.load()
        guard case .failed("Hermes refused: no.") = model.content else { Issue.record("expected a failure"); return }
        fake.update {
            $0.errorsByPath = [:]
            $0.texts["/x/a.txt"] = text("ok")
        }
        await model.load()
        #expect(model.document != nil)
    }

    @Test("the highlighter's chunks cover every line once, long lines are cut, blank lines keep their height")
    func chunks() {
        let source = (1...130).map { $0.isMultiple(of: 10) ? "" : "line \($0)" }.joined(separator: "\n") + "\n"
        let lines = HighlightedLines.make(source, language: nil, chunkLines: 60)
        #expect(lines.lineCount == 130)
        #expect(lines.chunks.map(\.lineCount) == [60, 60, 10])
        #expect(lines.chunks.map(\.firstLine) == [1, 61, 121])
        #expect(lines.chunks[0].numbers.split(separator: "\n").count == 60)
        let long = HighlightedLines.make(String(repeating: "x", count: 10_000), language: nil)
        #expect(long.chunks[0].text.characters.count < 3_100)
        #expect(FileDocument.language(forFileName: "Dockerfile") == "dockerfile")
        #expect(FileDocument.language(forFileName: "x.py") == "python")
        #expect(FileDocument.language(forFileName: "x.unknownext") == nil)
    }

    @Test("the navigator pops to a folder on the stack, climbs above the root by starting again, and resolves the folder on screen")
    func navigation() {
        let navigator = FilesNavigator(root: "/a/b")
        #expect(navigator.currentFolder == "/a/b")
        let sub = FileEntry(name: "c", path: "/a/b/c", isDirectory: true)
        let deeper = FileEntry(name: "d", path: "/a/b/c/d", isDirectory: true)
        let file = FileEntry(name: "f.txt", path: "/a/b/c/d/f.txt", isDirectory: false)
        navigator.open(sub)
        navigator.open(deeper)
        navigator.open(file)
        #expect(navigator.currentFolder == "/a/b/c/d")
        navigator.go(to: "/a/b/c")
        #expect(navigator.path == [.folder("/a/b/c")])
        navigator.go(to: "/a/b")
        #expect(navigator.path.isEmpty && navigator.root == "/a/b")
        navigator.open(sub)
        navigator.go(to: "/a")
        #expect(navigator.root == "/a" && navigator.path.isEmpty, "an ancestor of the start folder becomes the new root")
        navigator.setRoot("/z", note: "moved")
        #expect(navigator.toast?.text == "moved")
    }

    @Test("a mention goes to the composer relative to the chat's folder, then the sheet closes")
    func mention() {
        let fake = FakeFiles()
        let store = FilesStore(service: fake, server: "s", defaults: TestDefaults.make())
        var received: [String] = []
        var closed = 0
        let launch = FilesLaunch(start: .folder("/w"), workingFolder: "/w", mention: { received.append($0) })
        let session = FilesSession(store: store, navigator: FilesNavigator(root: "/w"), launch: launch, dismiss: { closed += 1 })
        #expect(session.canMention)
        session.mention(FileEntry(name: "m.swift", path: "/w/src/m.swift", isDirectory: false))
        session.mention(FileEntry(name: "notes a", path: "/w/notes a", isDirectory: true))
        #expect(received == ["@file:src/m.swift", "@folder:`notes a`"])
        #expect(closed == 2)
        let plainLaunch = FilesLaunch(start: .profileDefault)
        let plain = FilesSession(store: store, navigator: FilesNavigator(root: "/w"), launch: plainLaunch, dismiss: {})
        #expect(!plain.canMention)
    }
}
