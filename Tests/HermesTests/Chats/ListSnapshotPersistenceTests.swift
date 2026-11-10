import Foundation
import HermesCore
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

    @Test func whatWasSavedIsLoadedBackByTheNextLaunch() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        persistence(directory: directory).save(rows)
        #expect(persistence(directory: directory).load() == rows, "a new value, as the next launch makes it")
    }

    @Test func aServerNeverSeenLoadsNothing() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(persistence(directory: directory).load() == nil, "no directory, no file")
        persistence(directory: directory).save(rows)
        #expect(persistence(server: "https://other.example", directory: directory).load() == nil)
        #expect(persistence(server: "https://hermes.example:8443", directory: directory).load() == nil, "the port is part of the server")
    }

    @Test func eachServerAndEachListKeepsItsOwnRows() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = [Row(id: "x", title: "Elsewhere")]
        let jobs = [Row(id: "job", title: "Morning briefing")]
        persistence(directory: directory).save(rows)
        persistence(server: "https://other.example", directory: directory).save(other)
        persistence("Schedules", directory: directory).save(jobs)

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
        #expect(url.deletingLastPathComponent().lastPathComponent == "ListSnapshots")
        #expect(url.lastPathComponent.hasPrefix("Chats-") && url.pathExtension == "json")
        #expect(!url.path.contains("example"), "a digest of the server, not its address")
        #expect(url == persistence(directory: directory).url, "the same server always maps to the same file")
    }

    @Test func aNewSaveReplacesTheOldOneAndEraseLeavesNothing() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = persistence(directory: directory)
        store.save(rows)
        store.save([Row(id: "c", title: "Third")])
        #expect(store.load() == [Row(id: "c", title: "Third")])

        store.erase()
        #expect(store.load() == nil)
        store.erase()
        #expect(store.load() == nil, "erasing what is not there is fine")
        store.save([])
        #expect(store.load()?.isEmpty == true, "an empty list is a list, not a missing file")
    }

    @Test func aFileThatCannotBeReadLoadsAsNothingAndTheNextSaveRepairsIt() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = persistence(directory: directory)
        store.save(rows)
        let url = try #require(store.url)

        try Data("not json".utf8).write(to: url)
        #expect(store.load() == nil, "truncated or foreign bytes")
        try Data(#"{"rows": []}"#.utf8).write(to: url)
        #expect(store.load() == nil, "another shape")
        try Data(#"[{"id": "a"}]"#.utf8).write(to: url)
        #expect(store.load() == nil, "a row that lost a field")

        store.save(rows)
        #expect(store.load() == rows)
    }

    @Test func aBackgroundWriteLandsOnTheSameFile() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = persistence(directory: directory)
        await store.saveInBackground(rows)
        #expect(store.load() == rows)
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

    @Test func chatsKeepsTheFirstThirtyRowsPinnedFirstAndTheNextLaunchStartsFromThem() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ListSnapshotPersistence<[SessionSummary]>(name: "Chats", server: server, directory: directory)
        // 45 sessions, newest first; the two pinned ones are the oldest.
        let sessions = (0..<43).map { makeSession("s\($0)", hoursAgo: Double($0) + 1) }
            + [makeSession("pin-1", pinned: true, hoursAgo: 900), makeSession("pin-2", pinned: true, hoursAgo: 901)]
        let (model, _) = chatModel(sessions, snapshot: store)
        #expect(model.lastLaunchRows.isEmpty, "a first launch with this server")

        await model.loadIfNeeded()
        #expect(await eventually { store.load() != nil })

        let saved = try #require(store.load())
        #expect(saved.count == ChatListViewModel.snapshotLimit)
        #expect(ChatListViewModel.snapshotLimit == 30)
        #expect(saved.prefix(2).map(\.id) == ["pin-1", "pin-2"], "pinned rows first, as the list shows them")
        #expect(saved.dropFirst(2).map(\.id) == (0..<28).map { "s\($0)" }, "then the newest, in the list's order")

        // The next launch.
        let (relaunched, _) = chatModel([], snapshot: store)
        #expect(relaunched.lastLaunchRows == saved)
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
        #expect(await eventually { store.load() != nil })
        #expect(try #require(store.load()).map(\.id) == ["b", "a"])

        let url = try #require(store.url)
        let written = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        await model.refresh()
        try await Task.sleep(for: .milliseconds(100))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == written)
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
        #expect(await eventually { store.load() != nil })

        let saved = try #require(store.load())
        #expect(saved.count == 40, "no bound: the loading state shows every job")
        let relaunched = CronViewModel(
            cron: FakeCron(), gateway: FakeGateway(), sleep: ManualSleeper().sleep, now: { testNow }, snapshot: store
        )
        #expect(relaunched.lastLaunchJobs.map(\.id) == jobs.map(\.id))
        #expect(relaunched.lastLaunchJobs.map(\.enabled) == jobs.map(\.enabled))
        let strangerStore = ListSnapshotPersistence<[CronRowSnapshot]>(name: "Schedules", server: "https://other.example", directory: directory)
        let stranger = CronViewModel(
            cron: FakeCron(), gateway: FakeGateway(), sleep: ManualSleeper().sleep, now: { testNow }, snapshot: strangerStore
        )
        #expect(stranger.lastLaunchJobs.isEmpty)
    }
}
