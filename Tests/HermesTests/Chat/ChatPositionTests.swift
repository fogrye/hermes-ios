// swiftlint:disable line_length - scripted fixtures and expectations spell out whole values
import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// Where a chat opens: on the place the reader left it at (a long chat, with the rendered window moved back to hold that row,
/// from the cache in the first frame or from the first server copy), at the end when it was left there or from outside (a
/// share, a Live Activity), with a dot on the jump button when something came in below meanwhile. And the store that keeps the
/// places, and the Settings row for the saved chats.
@MainActor
struct ChatPositionTests {
    private let server = "https://hermes.example"

    /// `count` rows: odd rowIDs are the reader's messages (entry `row-N`), even ones replies (entry `row-N#0`).
    private func history(_ count: Int) -> [RawMessage] {
        (1...count).map { index in
            RawMessage(
                rowID: index, role: index.isMultiple(of: 2) ? .assistant : .user,
                content: index.isMultiple(of: 2) ? "Answer \(index)." : "Question \(index)",
                timestamp: Date(timeIntervalSince1970: Double(index))
            )
        }
    }

    private let target = ChatTarget.session(Fixture.summary(id: "s1"))
    private let key = SessionKey(id: "s1", profile: nil)

    private func store(saving position: TranscriptPosition?) -> TranscriptPositionStore {
        let store = TranscriptPositionStore()
        store.save(position, for: TranscriptPositionStore.key(SessionKey(id: "s1", profile: nil)))
        return store
    }

    private func place(_ ids: String..., last: String? = "row-900#0") -> TranscriptPosition {
        TranscriptPosition(anchors: ids.enumerated().map { .init(id: $1, offset: Double(-20 - $0 * 90)) }, lastID: last)
    }

    // MARK: Opening

    @Test("a chat opens, in its first frame, on the place it was left at: the window reaches that row")
    func cachedChatOpensOnItsPlace() {
        let rows = history(900)
        let plain = ChatHarness(target: target, history: rows, cached: rows)
        #expect(!plain.model.entries.contains { $0.id == "row-21" }, "without a place the window holds the newest page only")
        #expect(plain.model.openPosition == nil)

        let position = place("row-21", "row-20#0", "row-19")
        let harness = ChatHarness(target: target, history: rows, cached: rows, positions: store(saving: position))
        #expect(harness.model.openPosition == position, "the transcript is given the place for its first layout")
        #expect(harness.model.entries.contains { $0.id == "row-21" }, "the rows the reader left are in the first frame")
        #expect(harness.model.phase == .ready && !harness.model.unreadBelow)
    }

    @Test("a chat that is not cached yet opens on its place when the first server copy lands")
    func uncachedChatOpensOnItsPlace() async {
        let rows = history(900)
        let position = place("row-21", "row-20#0")
        let harness = ChatHarness(target: target, history: rows, positions: store(saving: position))
        #expect(harness.model.openPosition == nil && harness.model.phase == .loading, "nothing to show a place in yet")
        await harness.start()
        #expect(harness.model.openPosition == position)
        #expect(harness.model.entries.contains { $0.id == "row-21" })
        harness.stop()
    }

    @Test("a chat left at its end, or never left, opens at its end")
    func atTheEnd() async {
        let rows = history(900)
        let harness = ChatHarness(target: target, history: rows, cached: rows, positions: store(saving: .end(lastID: "row-900#0")))
        #expect(harness.model.openPosition == nil)
        #expect(!harness.model.entries.contains { $0.id == "row-21" })
        await harness.start()
        #expect(harness.model.openPosition == nil && !harness.model.unreadBelow)
        harness.stop()
    }

    @Test("a row that is gone falls back to the nearest earlier one: the window holds the first that is still there")
    func missingRow() {
        let rows = history(900)
        let position = place("row-gone", "row-31", "row-30#0")
        let harness = ChatHarness(target: target, history: rows, cached: rows, positions: store(saving: position))
        #expect(harness.model.entries.contains { $0.id == "row-31" })
        #expect(harness.model.openPosition == position, "the transcript makes the same choice with the rows it has")
    }

    @Test("a position whose rows are all gone does not move the window")
    func everyRowGone() {
        let rows = history(900)
        let harness = ChatHarness(target: target, history: rows, cached: rows, positions: store(saving: place("a", "b")))
        let plain = ChatHarness(target: target, history: rows, cached: rows)
        #expect(harness.model.entries.map(\.id) == plain.model.entries.map(\.id))
    }

    // MARK: Content that arrived meanwhile

    @Test("rows that arrived below the place while the reader was away dot the jump button once the server's copy lands")
    func unreadBelow() async {
        let cached = history(10)
        let position = TranscriptPosition(anchors: [.init(id: "row-3", offset: -10)], lastID: "row-10#0")
        let grown = ChatHarness(
            target: target, history: history(14), cached: cached, positions: store(saving: position)
        )
        #expect(!grown.model.unreadBelow, "the cached copy is what the reader saw")
        await grown.start()
        #expect(await eventually { grown.model.unreadBelow }, "four newer rows are below")
        grown.stop()

        let same = ChatHarness(target: target, history: cached, cached: cached, positions: store(saving: position))
        await same.start()
        #expect(await eventually { same.model.restoredPosition == nil }, "the server's copy was compared with the place")
        #expect(!same.model.unreadBelow, "nothing new: no dot")
        same.stop()

        // Also when the chat was not cached and the place is applied to the first copy.
        let fresh = ChatHarness(target: target, history: history(14), positions: store(saving: position))
        await fresh.start()
        #expect(fresh.model.openPosition == position && fresh.model.unreadBelow)
        fresh.stop()
    }

    // MARK: Saving

    @Test("the transcript's report is kept for the chat, a new chat has none to keep, and the end is not a place")
    func savesWhatTheTranscriptReports() {
        let positions = TranscriptPositionStore()
        let harness = ChatHarness(target: target, history: history(4), cached: history(4), positions: positions)
        let position = place("row-3", "row-2#0", last: "row-4#0")
        harness.model.savePosition(position)
        #expect(positions.position(for: TranscriptPositionStore.key(key)) == position)
        harness.model.savePosition(.end(lastID: "row-4#0"))
        #expect(positions.position(for: TranscriptPositionStore.key(key)) == nil, "back at the end: the next open goes there")

        let fresh = ChatHarness(target: .newChat(profile: nil), positions: positions)
        fresh.model.savePosition(position)
        #expect(positions.isEmpty)
    }

    @Test("a share and a Live Activity open a chat at its end: the place is forgotten before the screen is made")
    func openingFromOutsideGoesToTheEnd() async {
        let session = makeSession()
        let summary = Fixture.summary(id: "s1")
        let roomID = "room-1"
        session.positions.save(place("row-21"), for: TranscriptPositionStore.key(key))
        session.positions.save(place("row-5"), for: TranscriptPositionStore.key(room: roomID))
        session.positions.save(place("row-7"), for: TranscriptPositionStore.key(SessionKey(id: "other", profile: nil)))

        session.openAtEnd(.session(summary))
        #expect(session.positions.position(for: TranscriptPositionStore.key(key)) == nil)
        #expect(session.positions.position(for: TranscriptPositionStore.key(SessionKey(id: "other", profile: nil))) != nil)

        // A Bot Chat is the agent's session: its key carries the agent.
        let bot = Fixture.bot(name: "scout", canonical: "bc1")
        session.positions.save(place("row-9"), for: TranscriptPositionStore.key(SessionKey(id: "bc1", profile: "scout")))
        session.openAtEnd(.bot(bot))
        #expect(session.positions.position(for: TranscriptPositionStore.key(SessionKey(id: "bc1", profile: "scout"))) == nil)

        session.openAtEnd(room: RoomEventFixture.room(roomID, members: ["scout"]))
        #expect(session.positions.position(for: TranscriptPositionStore.key(room: roomID)) == nil)
        await session.end()
    }

    // MARK: The store

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("positions-\(UUID().uuidString)", isDirectory: true)
    }

    private func persisted(_ directory: URL, delay: Duration = .milliseconds(1)) -> (TranscriptPositionStore, ServerCache) {
        let cache = ServerCache(server: server, directory: directory)
        return (TranscriptPositionStore(persistence: ListSnapshotPersistence(name: "Positions", cache: cache), saveDelay: delay), cache)
    }

    @Test("places survive a relaunch, per chat, in the server's cache directory")
    func storeRoundTrip() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (store, cache) = persisted(directory)
        let chat = TranscriptPositionStore.key(key)
        let room = TranscriptPositionStore.key(room: "r1")
        store.save(place("row-21"), for: chat)
        store.save(place("evt-4", last: "evt-9"), for: room)
        #expect(await eventually { cache.writesIssued > 0 })
        await cache.settled()

        let (next, _) = persisted(directory)
        #expect(next.position(for: chat) == place("row-21"))
        #expect(next.position(for: room) == place("evt-4", last: "evt-9"))
        #expect(next.count == 2)
        let (other, _) = (TranscriptPositionStore(persistence: ListSnapshotPersistence(
            name: "Positions", cache: ServerCache(server: "https://other.example", directory: directory)
        )), 0)
        #expect(other.isEmpty, "another server has its own places")
    }

    @Test("a place saved again is not written again, the end forgets, and writes are coalesced")
    func storeWrites() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (store, cache) = persisted(directory)
        let chat = TranscriptPositionStore.key(key)
        store.save(place("row-21"), for: chat)
        store.save(place("row-22"), for: chat)
        store.save(place("row-23"), for: chat)
        #expect(cache.writesIssued == 0, "nothing is written while the changes keep coming")
        #expect(await eventually { cache.writesIssued == 1 })
        store.save(place("row-23"), for: chat)
        await cache.settled()
        #expect(cache.writesIssued == 1)
        store.save(.end(), for: chat)
        #expect(await eventually { cache.writesIssued == 2 })
        await cache.settled()
        #expect(persisted(directory).0.isEmpty)
    }

    @Test("only the most recently saved places are kept")
    func storeIsBounded() {
        let saved = (0..<(TranscriptPositionStore.limit + 30)).map {
            TranscriptPositionStore.Saved(
                key: "chat:\($0)", position: place("row-1"), savedAt: Date(timeIntervalSince1970: Double($0))
            )
        }
        let kept = TranscriptPositionStore.bounded(saved)
        #expect(kept.count == TranscriptPositionStore.limit)
        #expect(kept.first?.key == "chat:\(TranscriptPositionStore.limit + 29)")
        #expect(!kept.contains { $0.key == "chat:0" })
    }

    @Test("an agent's places go with it, sign-out wipes them, and nothing is written afterwards")
    func storeGoesWithTheAccount() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (store, cache) = persisted(directory)
        store.save(place("row-1"), for: TranscriptPositionStore.key(SessionKey(id: "a", profile: "scout")))
        store.save(place("row-1"), for: TranscriptPositionStore.key(SessionKey(id: "a", profile: nil)))
        store.forget(profile: "scout")
        #expect(store.position(for: TranscriptPositionStore.key(SessionKey(id: "a", profile: "scout"))) == nil)
        #expect(store.position(for: TranscriptPositionStore.key(SessionKey(id: "a", profile: nil))) != nil, "the default agent's chat stays")
        #expect(await eventually { cache.writesIssued > 0 })
        await cache.settled()

        store.removeAll()
        await cache.wipe()
        store.save(place("row-1"), for: TranscriptPositionStore.key(key))
        try? await Task.sleep(for: .milliseconds(30))
        await cache.settled()
        #expect(persisted(directory).0.isEmpty)
        #expect(cache.directory.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    // MARK: Settings

    @Test("Settings shows what the saved chats take and clears them, reading the figure again afterwards")
    func settingsRow() async {
        var bytes = 12_345
        var clears = 0
        let dashboard = FakeDashboard()
        let model = SettingsViewModel(
            account: FakeAuth.account, dashboard: dashboard, preferences: Preferences(defaults: TestDefaults.make()),
            catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral(),
            storage: CacheStorage(size: { bytes }, clear: { clears += 1; bytes = 0 }), signOut: {}
        )
        #expect(model.hasStorage && model.storedBytes == nil, "the row is there with a placeholder until the figure is read")
        await model.refreshStorage()
        #expect(model.storedBytes == 12_345)
        await model.clearStorage()
        #expect(clears == 1 && model.storedBytes == 0)
        #expect(SettingsView.sizeText(1_500_000) == ByteCountFormatter.string(fromByteCount: 1_500_000, countStyle: .file))

        let without = SettingsViewModel(
            account: FakeAuth.account, dashboard: dashboard, preferences: Preferences(defaults: TestDefaults.make()),
            catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral(), signOut: {}
        )
        #expect(!without.hasStorage, "a session without a cache directory has no row")
    }

    // MARK: Group chats

    @Test("a group chat opens on the place it was left at, from its cached log in the first frame, and dots the jump button for new rows")
    func groupChatPlace() async throws {
        let service = FakeRoomService()
        let hosted = RoomEventFixture.room("r1", members: ["scout", "scribe"])
        service.seed(hosted, events: (1...40).map { RoomEventFixture.userMessage("r1", seq: $0, text: "message \($0)") })
        let cache = RoomLogCache()
        let positions = TranscriptPositionStore()

        // A first visit reads the log into the cache.
        let first = RoomViewModel(room: hosted, service: service, sleep: noSleep, now: { testNow }, cache: cache, positions: positions)
        await first.open()
        let ids = first.rows.map(\.id)
        #expect(ids.count == 40 && first.openPosition == nil)
        first.savePosition(TranscriptPosition(anchors: [.init(id: ids[20], offset: -12), .init(id: ids[19], offset: -80)], lastID: ids[39]))

        // The next visit: the cached log paints, and the place is there for the first layout.
        let second = RoomViewModel(room: hosted, service: service, sleep: noSleep, now: { testNow }, cache: cache, positions: positions)
        #expect(second.openPosition?.anchors.first?.id == ids[20], "from the cached log, before any request")
        #expect(!second.unreadBelow)
        service.append(RoomEventFixture.memberMessage("r1", seq: 41, member: "scout", text: "while you were away"))
        await second.open()
        #expect(second.unreadBelow, "a message arrived below the place")

        // A room that was left at its end, or from outside, opens there.
        positions.forget(TranscriptPositionStore.key(room: "r1"))
        let third = RoomViewModel(room: hosted, service: service, sleep: noSleep, now: { testNow }, cache: cache, positions: positions)
        #expect(third.openPosition == nil)
        await third.open()
        #expect(third.openPosition == nil && !third.unreadBelow)
    }

    @Test("a group chat that is not cached takes its place from the first read")
    func groupChatPlaceFromTheFirstRead() async throws {
        let service = FakeRoomService()
        let hosted = RoomEventFixture.room("r1", members: ["scout", "scribe"])
        service.seed(hosted, events: (1...40).map { RoomEventFixture.userMessage("r1", seq: $0, text: "message \($0)") })
        let reader = RoomViewModel(room: hosted, service: service, sleep: noSleep, now: { testNow })
        await reader.open()
        let ids = reader.rows.map(\.id)

        let positions = TranscriptPositionStore()
        positions.save(
            TranscriptPosition(anchors: [.init(id: ids[7], offset: 5)], lastID: ids[39]), for: TranscriptPositionStore.key(room: "r1")
        )
        let model = RoomViewModel(room: hosted, service: service, sleep: noSleep, now: { testNow }, positions: positions)
        #expect(model.openPosition == nil)
        await model.open()
        #expect(model.openPosition?.anchors.first?.id == ids[7])
        #expect(!model.unreadBelow)
        #expect(RoomViewModel.isStablePositionID(ids[7]))
        #expect(!RoomViewModel.isStablePositionID("pending:1") && !RoomViewModel.isStablePositionID("typing:scout"))
        #expect(!RoomViewModel.isStablePositionID("approval:x") && !RoomViewModel.isStablePositionID("room.paused"))
    }

    // MARK: Session

    private func makeSession() -> AppSession {
        AppSession(
            account: FakeAuth.account, dashboard: FakeDashboard(), gateway: FakeGateway(), cron: FakeCron(), memory: FakeMemory(),
            projects: FakeProjects(), preferences: Preferences(defaults: TestDefaults.make()),
            media: MediaFactory(
                makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { _, _, _ in FakeTranscriber(result: .success("")) }
            ),
            defaults: TestDefaults.make(), sleep: noSleep, signOut: {}
        )
    }
}
// swiftlint:enable line_length
