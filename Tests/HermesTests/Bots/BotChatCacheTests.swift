// swiftlint:disable line_length - scripted fixtures and expectations spell out whole values
import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// An agent's Bot Chat is a hidden session the chat list never reports: its saved copy is keyed by the agent and the live
/// session its roster row resolves to, kept current and warm by the Bots list, refetched when the screen closes after live
/// events, restored in the first frame (and on its place, offline too), and wiped with the account like any other chat.
@MainActor
struct BotChatCacheTests {
    private let server = "https://hermes.example"

    private func bot(
        _ name: String,
        id: String? = "bc",
        tip: String? = nil,
        pinned: Bool = false,
        hidden: Bool = false,
        active: TimeInterval = 100,
        count: Int = 4
    ) -> BotProfile {
        BotProfile(
            name: name, isDefault: name == "default",
            canonicalSession: id.map { BotSessionRef(id: $0, resolvedID: tip, lastActive: Date(timeIntervalSince1970: active), messageCount: count) },
            meta: BotMeta(pinned: pinned, hidden: hidden)
        )
    }

    private func history(_ count: Int) -> [RawMessage] {
        (1...count).map { index in
            RawMessage(
                rowID: index, role: index.isMultiple(of: 2) ? .assistant : .user,
                content: index.isMultiple(of: 2) ? "Answer \(index)." : "Question \(index)",
                timestamp: Date(timeIntervalSince1970: Double(index))
            )
        }
    }

    private func place(_ ids: String...) -> TranscriptPosition {
        TranscriptPosition(anchors: ids.enumerated().map { .init(id: $1, offset: Double(-20 - $0 * 90)) }, lastID: "row-900#0")
    }

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("botchatcache-\(UUID().uuidString)", isDirectory: true)
    }

    private func launch(_ directory: URL) -> (cache: TranscriptCache, server: ServerCache) {
        let serverCache = ServerCache(server: server, directory: directory)
        let cache = TranscriptCache(
            persistence: ListSnapshotPersistence(name: "Previews", cache: serverCache), disk: TranscriptDisk(cache: serverCache),
            diskDelay: .milliseconds(1)
        )
        return (cache, serverCache)
    }

    private func makeSession(dashboard: FakeDashboard, gateway: FakeGateway) -> AppSession {
        AppSession(
            account: FakeAuth.account, dashboard: dashboard, gateway: gateway, cron: FakeCron(), memory: FakeMemory(),
            projects: FakeProjects(), preferences: Preferences(defaults: TestDefaults.make()),
            media: MediaFactory(
                makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { _, _, _ in FakeTranscriber(result: .success("")) }
            ),
            defaults: TestDefaults.make(), sleep: noSleep, signOut: {}
        )
    }

    // MARK: Keys

    @Test("a Bot Chat is keyed by the agent and the live session its roster row resolves to")
    func keys() {
        typealias Listed = TranscriptCache.ListedChat
        #expect(Listed(botChatOf: bot("scout", id: "reg", tip: "tip"))?.key == SessionKey(id: "tip", profile: "scout"))
        #expect(Listed(botChatOf: bot("scout", id: "reg"))?.key == SessionKey(id: "reg", profile: "scout"))
        #expect(Listed(botChatOf: bot("default", id: "x"))?.key == SessionKey(id: "x", profile: nil), "the default agent is the unscoped profile")
        #expect(Listed(botChatOf: bot("beacon", id: nil)) == nil)
        let target = ChatTarget.bot(bot("scout", id: "reg", tip: "tip"))
        #expect(target.storedID == "tip" && target.profile == "scout", "the chat screen opens the very key the roster lists")
    }

    @Test("two agents' Bot Chats with the same session id are two copies, on disk too; an agent's go with it; Storage counts and clears them")
    func perAgentOnDisk() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        let mine = SessionKey(id: "bc", profile: nil)
        let scout = SessionKey(id: "bc", profile: "scout")
        first.cache.store(history(2), projection: ProjectedHistory(rows: history(2)), for: mine)
        first.cache.store(history(4), projection: ProjectedHistory(rows: history(4)), for: scout)
        first.cache.flushDisk()
        await first.server.settled()

        let second = launch(directory)
        #expect(try #require(second.cache.history(for: mine)).projection.items.count == 2)
        #expect(try #require(second.cache.history(for: scout)).projection.items.count == 4)
        #expect(await second.cache.storedBytes() > 0, "Settings → Storage → Saved Chats counts them")

        second.cache.remove(profile: "scout")
        #expect(second.cache.contains(mine) && !second.cache.contains(scout))
        await second.cache.clear()
        await second.server.settled()
        #expect(await second.cache.storedBytes() == 0 && !second.cache.contains(mine))
    }

    @Test("the roster kept for the next launch holds the Bot Chat's live session: a cold or offline open finds the copy saved under it")
    func rosterKeepsTheTip() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gateway = FakeGateway()
        gateway.update { $0.bots = [bot("scout", id: "reg", tip: "tip")] }
        let first = BotsViewModel(gateway: gateway, looks: AgentLookPersistence(server: server, directory: directory), sleep: { _ in })
        await first.loadIfNeeded()
        await first.persistenceFlushed()

        let second = BotsViewModel(gateway: FakeGateway(), looks: AgentLookPersistence(server: server, directory: directory), sleep: { _ in })
        #expect(second.bots.first?.canonicalSession?.openID == "tip", "seeded from disk, before any request")

        // A roster written before the tip was kept has none: the registry id stands in.
        let old = #"{"name":"scout","sessionID":"reg","pinned":false,"hidden":false}"#
        let snapshot = try JSONDecoder().decode(BotRowSnapshot.self, from: Data(old.utf8))
        #expect(snapshot.profile(look: nil).canonicalSession?.openID == "reg")
    }

    // MARK: Staleness and warming

    @Test("the roster says when a Bot Chat's copy is out of date: a changed stamp drops it, the same one keeps it")
    func rosterStamps() {
        let cache = TranscriptCache()
        let key = SessionKey(id: "tip", profile: "scout")
        cache.store(history(4), for: key)
        #expect(cache.botChatsListed([bot("scout", id: "reg", tip: "tip")]).isEmpty && cache.contains(key))
        #expect(cache.botChatsListed([bot("scout", id: "reg", tip: "tip")]).isEmpty && cache.contains(key))
        #expect(cache.botChatsListed([bot("scout", id: "reg", tip: "tip", active: 200, count: 6)]) == [key])
        #expect(!cache.contains(key))
    }

    @Test("the Bot Chats kept warm are the pinned agents' and the newest, never a hidden agent's or one without a chat")
    func candidates() {
        var bots = (0..<10).map { bot("a\($0)", id: "c\($0)", active: Double($0)) }
        bots += [bot("p1", id: "pc1", pinned: true, active: 1), bot("p2", id: "pc2", pinned: true, active: 50)]
        bots += [bot("hid", id: "hc", hidden: true, active: 999), bot("none", id: nil)]
        #expect(HistoryPrefetcher.botChatCandidates(in: bots).map(\.id) == ["pc2", "pc1", "c9", "c8", "c7", "c6", "c5"])
    }

    @Test("loading the Bots list warms the Bot Chats under the live session, and the roster's next stamp fetches a changed one again")
    func rosterWarmsBotChats() async {
        let dashboard = FakeDashboard()
        let gateway = FakeGateway()
        dashboard.update { $0.messagesResult = .success(Fixture.history()) }
        gateway.update { $0.bots = [bot("scout", id: "reg", tip: "tip"), bot("default", id: "dc")] }
        let session = makeSession(dashboard: dashboard, gateway: gateway)
        session.begin()
        let scout = SessionKey(id: "tip", profile: "scout")
        #expect(await eventually { session.transcripts.contains(scout) && session.transcripts.contains(SessionKey(id: "dc", profile: nil)) })
        let calls = dashboard.calls.filter { $0.hasPrefix("messages(") }
        #expect(calls.contains("messages(tip)") && !calls.contains("messages(reg)"))

        gateway.update { $0.bots = [bot("scout", id: "reg", tip: "tip", active: 200, count: 6), bot("default", id: "dc")] }
        await session.bots.refresh()
        #expect(await eventually { dashboard.calls.filter { $0 == "messages(tip)" }.count == 2 })
        #expect(dashboard.calls.filter { $0 == "messages(dc)" }.count == 1, "an unchanged Bot Chat is not fetched again")

        await session.end()
        #expect(!session.transcripts.contains(scout), "sign-out wipes the Bot Chats with the rest")
    }

    @Test("a refetch fills a dropped copy (also after Clear Saved Chats), and does nothing for a copy that is there or after the end")
    func refetch() async {
        let dashboard = FakeDashboard()
        dashboard.update { $0.messagesResult = .success(Fixture.history()) }
        let cache = TranscriptCache()
        let prefetcher = HistoryPrefetcher(dashboard: dashboard, cache: cache)
        let key = SessionKey(id: "bc1", profile: "scout")
        prefetcher.refetch(key)
        #expect(await eventually { cache.contains(key) })
        prefetcher.refetch(key)
        await drainMainActor()
        #expect(dashboard.calls.filter { $0 == "messages(bc1)" }.count == 1)

        await cache.clear()
        prefetcher.prefetch(keys: [key])
        await drainMainActor()
        #expect(!cache.contains(key), "the background prefetch stays off after Clear")
        prefetcher.refetch(key)
        #expect(await eventually { cache.contains(key) }, "a chat that was opened is stored as ever")

        prefetcher.stop()
        cache.remove(key)
        prefetcher.refetch(key)
        await drainMainActor()
        #expect(!cache.contains(key))
    }

    @Test("leaving a Bot Chat that took live events fetches its copy again at once; one that stayed quiet keeps it")
    func leaving() async {
        let target = ChatTarget.bot(bot("scout", id: "reg", tip: "tip"))
        let key = SessionKey(id: "tip", profile: "scout")
        let quiet = ChatHarness(target: target, history: Fixture.history(), cached: Fixture.history())
        await quiet.start()
        quiet.stop()
        await drainMainActor()
        #expect(quiet.refetchedChats.keys.isEmpty && quiet.context.transcripts.contains(key))

        let busy = ChatHarness(target: target, history: Fixture.history(), cached: Fixture.history())
        await busy.start()
        busy.emit(.messageDelta(text: "x", segment: nil, turnID: nil), runtimeID: "rt-tip")
        _ = await eventually { busy.model.eventCount == 1 }
        busy.stop()
        #expect(await eventually { busy.refetchedChats.keys == [key] })
        #expect(!busy.context.transcripts.contains(key), "the out-of-date copy is gone until the refetch lands")
    }

    // MARK: Opening

    @Test("a Bot Chat opens in its first frame from the copy under the agent and the live session, on the place it was left at, and stores what it fetches there")
    func opensOnItsPlace() async {
        let rows = history(900)
        let position = place("row-21", "row-20#0", "row-19")
        let positions = TranscriptPositionStore()
        positions.save(position, for: TranscriptPositionStore.key(SessionKey(id: "tip", profile: "scout")))
        let target = ChatTarget.bot(bot("scout", id: "reg", tip: "tip"))
        let harness = ChatHarness(target: target, history: rows, cached: rows, positions: positions)
        #expect(harness.model.phase == .ready && harness.model.openPosition == position)
        #expect(harness.model.entries.contains { $0.id == "row-21" }, "the rows the reader left are in the first frame")

        let fresh = ChatHarness(target: target, history: rows)
        await fresh.start()
        #expect(fresh.context.transcripts.contains(SessionKey(id: "tip", profile: "scout")))
        fresh.stop()
        harness.stop()
    }

    @Test("another agent's Bot Chat with the same session id neither shows that copy nor that place")
    func otherAgentsChatIsAnotherChat() {
        let rows = history(900)
        let positions = TranscriptPositionStore()
        positions.save(place("row-21"), for: TranscriptPositionStore.key(SessionKey(id: "bc", profile: "scout")))
        let cache = TranscriptCache()
        cache.store(rows, for: SessionKey(id: "bc", profile: "scout"))
        func open(_ agent: String) -> ChatViewModel {
            let dashboard = FakeDashboard()
            let gateway = FakeGateway()
            let context = ChatSessionContext.testing(dashboard: dashboard, gateway: gateway, transcripts: cache, positions: positions)
            return ChatViewModel(
                target: .bot(bot(agent, id: "bc")), dashboard: dashboard, gateway: gateway,
                preferences: Preferences(defaults: TestDefaults.make()), context: context,
                makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { FakeTranscriber(result: .success("")) }, haptics: .none, sleep: noSleep
            )
        }
        let scout = open("scout")
        #expect(scout.phase == .ready && scout.openPosition != nil)
        let other = open("default")
        #expect(other.phase == .loading && other.openPosition == nil)
    }

    @Test("a saved Bot Chat shows its transcript offline with the composer reconnecting; one never saved says so in place")
    func offline() async {
        let target = ChatTarget.bot(bot("scout", id: "reg", tip: "tip"))
        let saved = ChatHarness(target: target, history: Fixture.history(), cached: Fixture.history())
        saved.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        saved.begin()
        #expect(await eventually { saved.model.composer.isReconnecting })
        #expect(saved.model.phase == .ready && saved.model.transcript.userTexts == ["List two fruits"] && !saved.model.isUnavailableOffline)
        saved.stop()

        let unsaved = ChatHarness(target: target, history: Fixture.history())
        unsaved.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        unsaved.begin()
        #expect(await eventually { unsaved.model.isUnavailableOffline })
        unsaved.stop()
    }
}
// swiftlint:enable line_length
