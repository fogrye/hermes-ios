import Foundation
import HermesCore
import Synchronization
import Testing
@testable import Hermes

/// The rows of Chats and Schedules kept between launches: the loading state of the next launch draws them, so the answer
/// replaces them in place.
@MainActor
struct ListSnapshotPersistenceTests {
    private struct Row: Codable, Equatable, Sendable {
        var id: String
        var title: String
    }

    private let server = "https://hermes.example"

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("listsnapshots-\(UUID().uuidString)", isDirectory: true)
    }

    private func persistence(
        _ name: String = "Chats", server: String? = nil, directory: URL
    ) -> ListSnapshotPersistence<[Row]> {
        ListSnapshotPersistence<[Row]>(name: name, server: server ?? self.server, directory: directory)
    }

    private let rows = [Row(id: "a", title: "First"), Row(id: "b", title: "Second")]

    // MARK: The file

    @Test func whatWasSavedIsLoadedBackByTheNextLaunch() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        await persistence(directory: directory).save(rows).value
        #expect(persistence(directory: directory).load() == rows, "a new value, as the next launch makes it")
    }

    @Test func aServerNeverSeenLoadsNothing() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(persistence(directory: directory).load() == nil, "no directory, no file")
        await persistence(directory: directory).save(rows).value
        #expect(persistence(server: "https://other.example", directory: directory).load() == nil)
        #expect(persistence(server: "https://hermes.example:8443", directory: directory).load() == nil, "the port is part of the server")
    }

    @Test func eachServerAndEachListKeepsItsOwnRows() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = [Row(id: "x", title: "Elsewhere")]
        let jobs = [Row(id: "job", title: "Morning briefing")]
        await persistence(directory: directory).save(rows).value
        await persistence(server: "https://other.example", directory: directory).save(other).value
        await persistence("Schedules", directory: directory).save(jobs).value

        #expect(persistence(directory: directory).load() == rows)
        #expect(persistence(server: "https://other.example", directory: directory).load() == other)
        #expect(persistence("Schedules", directory: directory).load() == jobs)
        #expect(persistence("Schedules", server: "https://other.example", directory: directory).load() == nil)
    }

    @Test func theFileNameNeverSpellsOutTheServer() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = persistence(directory: directory)
        let url = try #require(store.url)
        #expect(url.lastPathComponent == "Chats.json")
        #expect(url.deletingLastPathComponent().lastPathComponent == ServerCache.digest(server: server))
        #expect(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Servers")
        #expect(!url.path.contains("example"), "a digest of the server, not its address")
        #expect(url == persistence(directory: directory).url, "the same server always maps to the same file")
    }

    @Test func aNewSaveReplacesTheOldOneAndEraseLeavesNothing() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = persistence(directory: directory)
        store.save(rows)
        await store.save([Row(id: "c", title: "Third")]).value
        await store.cache.settled()
        #expect(store.load() == [Row(id: "c", title: "Third")])

        await store.erase().value
        #expect(store.load() == nil)
        await store.erase().value
        #expect(store.load() == nil, "erasing what is not there is fine")
        await store.save([]).value
        #expect(store.load()?.isEmpty == true, "an empty list is a list, not a missing file")
    }

    @Test func aFileThatCannotBeReadLoadsAsNothingAndTheNextSaveRepairsIt() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = persistence(directory: directory)
        await store.save(rows).value
        let url = try #require(store.url)

        try Data("not json".utf8).write(to: url)
        #expect(store.load() == nil, "truncated or foreign bytes")
        try Data(#"{"rows": []}"#.utf8).write(to: url)
        #expect(store.load() == nil, "another shape")
        try Data(#"[{"id": "a"}]"#.utf8).write(to: url)
        #expect(store.load() == nil, "a row that lost a field")

        await store.save(rows).value
        #expect(store.load() == rows)
    }

    @Test func writesAreOrderedWhateverOrderTheirTasksRunIn() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = persistence(directory: directory)
        for index in 0..<200 { store.save([Row(id: "\(index)", title: "Version \(index)")]) }
        await store.cache.settled()
        #expect(store.load() == [Row(id: "199", title: "Version 199")], "an older write never wins")
    }

    /// Encoding a snapshot is work for the writer, not for the main actor that issues the save.
    nonisolated private struct EncodeProbe: Codable, Sendable {
        static let onMain = Mutex<[Bool]>([])
        init() {}
        init(from decoder: any Decoder) throws {}
        func encode(to encoder: any Encoder) throws {
            Self.onMain.withLock { $0.append(Thread.isMainThread) }
            var container = encoder.singleValueContainer()
            try container.encode("probe")
        }
    }

    @Test func encodingAndWritingHappenOffTheMainActor() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ListSnapshotPersistence<EncodeProbe>(name: "Probe", server: server, directory: directory)
        await store.save(EncodeProbe()).value
        #expect(EncodeProbe.onMain.withLock { $0 } == [false])
        #expect(store.url.map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    // MARK: Sign-out

    @Test func wipingTheServerRemovesEverythingAndNothingIsWrittenAfterwards() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ServerCache(server: server, directory: directory)
        let chats = ListSnapshotPersistence<[Row]>(name: "Chats", cache: cache)
        let previews = ListSnapshotPersistence<[Row]>(name: "Previews", cache: cache)
        await chats.save(rows).value
        await previews.save(rows).value
        // Writes that are still queued when the account leaves are dropped, or removed with the rest.
        for index in 0..<50 { chats.save([Row(id: "\(index)", title: "late")]) }
        await cache.wipe()
        await cache.settled()
        #expect(chats.load() == nil && previews.load() == nil)
        #expect(cache.directory.map { !FileManager.default.fileExists(atPath: $0.path) } == true)

        await chats.save(rows).value
        await cache.settled()
        #expect(chats.load() == nil, "a write issued after the wipe never recreates the directory")
    }

    @Test func wipingOneServerLeavesTheOthers() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mine = ServerCache(server: server, directory: directory)
        let other = ServerCache(server: "https://other.example", directory: directory)
        await ListSnapshotPersistence<[Row]>(name: "Chats", cache: mine).save(rows).value
        await ListSnapshotPersistence<[Row]>(name: "Chats", cache: other).save(rows).value
        await mine.wipe()
        #expect(ListSnapshotPersistence<[Row]>(name: "Chats", cache: mine).load() == nil)
        #expect(ListSnapshotPersistence<[Row]>(name: "Chats", cache: other).load() == rows)
    }

    @Test func filesOfEarlierVersionsMoveIntoTheServerDirectory() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let digest = ServerCache.digest(server: server)
        let fileManager = FileManager.default
        let legacy = directory.appendingPathComponent("ListSnapshots", isDirectory: true)
        try fileManager.createDirectory(at: legacy, withIntermediateDirectories: true)
        try JSONEncoder().encode(rows).write(to: legacy.appendingPathComponent("Chats-\(digest).json"))
        let looks = directory.appendingPathComponent("AgentLooks/\(digest)", isDirectory: true)
        try fileManager.createDirectory(at: looks, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: looks.appendingPathComponent("roster.json"))

        let cache = ServerCache(server: server, directory: directory)
        #expect(ListSnapshotPersistence<[Row]>(name: "Chats", cache: cache).load() == rows, "the last launch's rows are not lost")
        #expect(cache.url("AgentLooks/roster.json").map { fileManager.fileExists(atPath: $0.path) } == true)
        #expect(!fileManager.fileExists(atPath: legacy.appendingPathComponent("Chats-\(digest).json").path))
    }

    // MARK: Chats keeps a bounded head of the list

    private func chatModel(
        _ sessions: [SessionSummary], snapshot: ListSnapshotPersistence<[SessionSummary]>
    ) -> (ChatListViewModel, FakeDashboard) {
        let dashboard = FakeDashboard()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: sessions.count)) }
        var configuration = ChatListViewModel.Configuration()
        configuration.pageSize = 100
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: FakeGateway(), pins: .isolated(), configuration: configuration,
            sleep: ManualSleeper().sleep, now: { testNow }, calendar: .testUTC, snapshot: snapshot
        )
        return (model, dashboard)
    }

    @Test func chatsKeepsTheFirstFiftyRowsPinnedFirstAndTheNextLaunchStartsFromThem() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ListSnapshotPersistence<[SessionSummary]>(name: "Chats", server: server, directory: directory)
        // 65 sessions, newest first; the two pinned ones are the oldest.
        let sessions = (0..<63).map { makeSession("s\($0)", hoursAgo: Double($0) + 1) }
            + [makeSession("pin-1", pinned: true, hoursAgo: 900), makeSession("pin-2", pinned: true, hoursAgo: 901)]
        let (model, _) = chatModel(sessions, snapshot: store)
        #expect(model.lastLaunchRows.isEmpty, "a first launch with this server")
        #expect(!model.hasRows)

        await model.loadIfNeeded()
        await store.cache.settled()

        let saved = try #require(store.load())
        #expect(saved.count == ChatListViewModel.snapshotLimit)
        #expect(ChatListViewModel.snapshotLimit == 50)
        #expect(saved.prefix(2).map(\.id) == ["pin-1", "pin-2"], "pinned rows first, as the list shows them")
        #expect(saved.dropFirst(2).map(\.id) == (0..<48).map { "s\($0)" }, "then the newest, in the list's order")

        // The next launch: the saved rows are the list's rows before any answer, and an unreachable server leaves them.
        let (relaunched, dashboard) = chatModel([], snapshot: store)
        #expect(relaunched.lastLaunchRows == saved)
        #expect(relaunched.hasRows, "the first frame draws the real rows")
        #expect(Set(relaunched.sessions.map(\.id)) == Set(saved.map(\.id)))
        dashboard.update { $0.sessionsResult = .failure(URLError(.notConnectedToInternet)) }
        await relaunched.loadIfNeeded()
        #expect(relaunched.loadState == .loaded, "no full-screen failure while rows are on hand")
        #expect(relaunched.hasRows)
        #expect(Set(relaunched.sessions.map(\.id)) == Set(saved.map(\.id)))
        // The server answers: the rows reconcile with what it says.
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: [makeSession("new")], total: 1)) }
        await relaunched.revalidate()
        #expect(relaunched.sessions.map(\.id) == ["new"])
        // Another server starts from nothing.
        let (stranger, _) = chatModel(
            [], snapshot: ListSnapshotPersistence<[SessionSummary]>(name: "Chats", server: "https://other.example", directory: directory)
        )
        #expect(stranger.lastLaunchRows.isEmpty)
    }

    @Test func aShortListIsKeptWholeAndAnUnchangedAnswerDoesNotWriteAgain() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ListSnapshotPersistence<[SessionSummary]>(name: "Chats", server: server, directory: directory)
        let (model, _) = chatModel([makeSession("a"), makeSession("b", pinned: true)], snapshot: store)
        await model.loadIfNeeded()
        await store.cache.settled()
        #expect(try #require(store.load()).map(\.id) == ["b", "a"])
        #expect(store.cache.writesIssued == 1)

        await model.refresh()
        await store.cache.settled()
        #expect(store.cache.writesIssued == 1, "the same rows are not written again")
    }

    // MARK: Schedules keeps every job

    @Test func schedulesKeepsEveryJobAndTheNextLaunchDrawsThemBeforeTheAnswer() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ListSnapshotPersistence<[CronRowSnapshot]>(name: "Schedules", server: server, directory: directory)
        let cron = FakeCron()
        let jobs = (0..<40).map { index in
            CronJob(
                id: "j\(index)", name: "Job \(index)", prompt: "p", schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
                enabled: index.isMultiple(of: 2), state: index.isMultiple(of: 2) ? "scheduled" : "paused",
                nextRunAt: testNow.addingTimeInterval(3_600)
            )
        }
        cron.update { $0.jobs = jobs }
        let model = CronViewModel(
            cron: cron, gateway: FakeGateway(), sleep: ManualSleeper().sleep, now: { testNow }, snapshot: store
        )
        #expect(model.lastLaunchJobs.isEmpty)
        await model.loadIfNeeded()
        await store.cache.settled()

        let saved = try #require(store.load())
        #expect(saved.count == 40, "no bound: the loading state shows every job")
        let relaunched = CronViewModel(
            cron: FakeCron(), gateway: FakeGateway(), sleep: ManualSleeper().sleep, now: { testNow }, snapshot: store
        )
        #expect(relaunched.lastLaunchJobs.map(\.id) == jobs.map(\.id))
        #expect(relaunched.lastLaunchJobs.map(\.enabled) == jobs.map(\.enabled))
        #expect(relaunched.jobs.map(\.id) == jobs.map(\.id), "the list's jobs before any answer, live")
        let strangerStore = ListSnapshotPersistence<[CronRowSnapshot]>(name: "Schedules", server: "https://other.example", directory: directory)
        let stranger = CronViewModel(
            cron: FakeCron(), gateway: FakeGateway(), sleep: ManualSleeper().sleep, now: { testNow }, snapshot: strangerStore
        )
        #expect(stranger.lastLaunchJobs.isEmpty)
    }
}
