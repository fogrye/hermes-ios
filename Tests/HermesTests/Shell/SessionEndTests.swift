import Foundation
import HermesCore
import HermesMedia
import Testing
@testable import Hermes

/// The session's dashboard also answers the file browser's routes, from the fake's own `FakeFiles`.
extension FakeDashboard: FilesServicing {
    func listFiles(path: String?) async throws -> FileListing { try await files.listFiles(path: path) }
    func defaultDirectory(profile: String?) async throws -> String { try await files.defaultDirectory(profile: profile) }
    func readText(path: String, profile: String?) async throws -> FileText { try await files.readText(path: path, profile: profile) }
    func download(
        _ entry: FileEntry, into directory: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> URL {
        try await files.download(entry, into: directory, progress: progress)
    }

    func upload(
        fileAt fileURL: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> FileEntry {
        try await files.upload(fileAt: fileURL, to: path, overwrite: overwrite, progress: progress)
    }

    func makeFolder(at path: String) async throws -> FileEntry { try await files.makeFolder(at: path) }
}

/// Ending a session stops everything it owns: nothing reaches the old server afterwards, and what the server's cached
/// lists held leaves the disk.
@MainActor
struct SessionEndTests {
    private func staged(_ name: String) throws -> StagedUpload {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("session-end-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(count: 10).write(to: url)
        return StagedUpload(url: url, filename: name, size: 10)
    }

    @Test func signingOutStopsUploadsAndSendsWhatWasStillUndoable() async throws {
        let h = AppModelTests.Harness(storedAccount: FakeAuth.account)
        let sessions = [SessionSummary(id: "s1", title: "One"), SessionSummary(id: "s2", title: "Two")]
        let prefetchGate = AsyncGate()
        h.dashboard.update {
            $0.sessionsResult = .success(SessionPage(sessions: sessions, total: 2))
            $0.messagesGate = prefetchGate
        }
        await h.model.launch()
        let session = try #require(h.session)
        await session.chatList.loadIfNeeded()

        // The prefetch of both chats is on the wire (held at the gate) when the session ends.
        #expect(await eventually { prefetchGate.waiterCount == 2 })
        #expect(session.prefetcher.activeCount == 2)

        // An upload is in flight with another one queued behind it, and a deleted chat is inside its undo window.
        let gate = AsyncGate()
        h.dashboard.files.update { $0.uploadGate = gate }
        let files = try #require(session.files)
        files.uploads.enqueue([try staged("1.txt"), try staged("2.txt")], into: "/in", existingNames: [])
        #expect(await eventually { gate.waiterCount == 1 })
        session.chatList.delete(try #require(session.chatList.sessions.first { $0.id == "s1" }))
        #expect(session.chatList.undoWindow.isOpen)
        #expect(!h.dashboard.calls.contains("delete(s1)"), "still inside its undo window")

        await h.model.signOut()
        #expect(session.prefetcher.activeCount == 0, "the prefetch that was in flight is abandoned")

        #expect(h.dashboard.calls.filter { $0 == "delete(s1)" }.count == 1, "what could still be undone was sent first")
        #expect(!session.chatList.undoWindow.hasPendingWork)
        let uploads = h.dashboard.files.calls(prefix: "upload")
        #expect(uploads == ["upload /in/1.txt overwrite=false"], "the file in flight had started; the queued one never does")

        // Nothing reaches the old server afterwards, whatever is let go or asked for: the transcripts the prefetch had
        // in flight come back now (and are dropped), the upload is released, a new one is queued, and a task that only
        // gets to the dashboard after the end finds it closed.
        let requests = h.dashboard.calls.count
        gate.open()
        prefetchGate.open()
        files.uploads.enqueue([try staged("3.txt")], into: "/in", existingNames: [])
        await files.uploads.waitUntilIdle()
        await #expect(throws: CancellationError.self) { _ = try await h.dashboard.messages(sessionID: "s1", profile: nil) }
        session.prefetcher.prefetch(sessions)
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.dashboard.files.calls(prefix: "upload") == uploads)
        #expect(h.dashboard.files.state.withLock { $0.uploaded.isEmpty }, "the cancelled upload did not finish")
        #expect(files.uploads.jobs.isEmpty)
        #expect(session.prefetcher.activeCount == 0)
        #expect(sessions.allSatisfy { !session.transcripts.contains($0.key) }, "an answer that arrives after the end is dropped")
        #expect(h.dashboard.calls.dropFirst(requests).isEmpty, "no request after the session ended")
    }

    @Test func downloadsInFlightAreCancelledWithTheSession() async throws {
        let h = AppModelTests.Harness(storedAccount: FakeAuth.account)
        await h.model.launch()
        let session = try #require(h.session)
        let files = try #require(session.files)
        let gate = AsyncGate()
        h.dashboard.files.update { $0.downloadGate = gate }
        let entry = FileEntry(name: "big.bin", path: "/in/big.bin", isDirectory: false, size: 10, modified: nil, mimeType: nil)
        let download = Task { try? await files.download(entry) }
        #expect(await eventually { gate.waiterCount == 1 })
        #expect(files.isDownloading(entry.path))

        await h.model.signOut()
        #expect(!files.isDownloading(entry.path))
        gate.open()
        #expect(await download.value == nil, "the cancelled download delivers nothing")
    }

    @Test func endingTheSessionWipesTheServersCachedLists() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("session-end-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ServerCache(server: FakeAuth.account.server.description, directory: directory)
        let session = AppSession(
            account: FakeAuth.account, dashboard: FakeDashboard(), gateway: FakeGateway(), cron: FakeCron(), memory: FakeMemory(),
            projects: FakeProjects(), preferences: Preferences(defaults: TestDefaults.make()),
            media: MediaFactory(
                makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { _, _, _ in FakeTranscriber(result: .success("")) }
            ),
            defaults: TestDefaults.make(), cache: cache, sleep: noSleep, signOut: {}
        )
        let chats = ListSnapshotPersistence<[SessionSummary]>(name: "Chats", cache: cache)
        await chats.save([SessionSummary(id: "a", title: "Private title")]).value
        #expect(chats.load()?.first?.title == "Private title")

        await session.end()

        #expect(chats.load() == nil)
        #expect(cache.directory.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
        // A list that rewrites its snapshot after the end does not bring the titles back.
        chats.save([SessionSummary(id: "a", title: "Private title")])
        await cache.settled()
        #expect(chats.load() == nil)
    }

    /// The staging folder is swept once at launch (`LiveComposition`), never when a session is made: the downloads of the
    /// session before it, a Quick Look or a share sheet may still be using it.
    @Test func makingAFileStoreLeavesTheStagingFolderAlone() {
        let directory = FileStaging.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = FilesStore(service: FakeFiles(), server: "https://test.example", defaults: TestDefaults.make())
        #expect(FileManager.default.fileExists(atPath: directory.path))
    }
}
