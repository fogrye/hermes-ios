import Foundation
import HermesChat
import HermesCore
import Testing
import UIKit
@testable import Hermes

/// Stale-while-revalidate: the session warms what the tabs show, a chat seen before opens complete, nothing starts empty.
@MainActor
struct LoadingPolishTests {
    // MARK: Harness

    private func makeSession(
        dashboard: FakeDashboard = FakeDashboard(), gateway: FakeGateway = FakeGateway()
    ) -> AppSession {
        AppSession(
            account: FakeAuth.account, dashboard: dashboard, gateway: gateway, cron: FakeCron(), memory: FakeMemory(),
            projects: FakeProjects(), preferences: Preferences(defaults: TestDefaults.make()),
            media: MediaFactory(
                makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { _, _, _ in FakeTranscriber(result: .success("")) }
            ),
            defaults: TestDefaults.make(), sleep: noSleep, signOut: {}
        )
    }

    private func summaries(_ count: Int, pinned: Set<Int> = []) -> [SessionSummary] {
        (0..<count).map { index in
            SessionSummary(
                id: "s\(index)", title: "Chat \(index)", pinned: pinned.contains(index),
                lastActive: testNow.addingTimeInterval(-Double(index) * 60)
            )
        }
    }

    private func messageCalls(_ dashboard: FakeDashboard) -> [String] {
        dashboard.calls.filter { $0.hasPrefix("messages(") }
    }

    /// A chat whose cache holds `history` (`nil`: never seen). Returns the context so tests can read what the chat wrote.
    private func makeChat(
        target: ChatTarget,
        history: [RawMessage]?,
        dashboard: FakeDashboard = FakeDashboard(),
        gateway: FakeGateway = FakeGateway(),
        fallbackModel: String? = nil
    ) -> (model: ChatViewModel, context: ChatSessionContext) {
        let transcripts = TranscriptCache()
        if let history, let stored = target.storedID {
            transcripts.store(history, for: SessionKey(id: stored, profile: target.profile))
        }
        let context = ChatSessionContext.testing(dashboard: dashboard, gateway: gateway, transcripts: transcripts)
        let model = ChatViewModel(
            target: target, dashboard: dashboard, gateway: gateway,
            preferences: Preferences(defaults: TestDefaults.make()),
            context: context,
            makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { FakeTranscriber(result: .success("")) },
            fallbackModel: fallbackModel, haptics: .none, sleep: noSleep
        )
        return (model, context)
    }

    // MARK: Session start

    @Test("the session loads chats, bots, settings facts and the newest transcripts when it starts, not when a tab opens")
    func sessionStartWarmsEverything() async {
        let dashboard = FakeDashboard()
        let gateway = FakeGateway()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: summaries(7), total: 7)) }
        gateway.update { $0.bots = [Fixture.bot(name: "helper")] }
        let session = makeSession(dashboard: dashboard, gateway: gateway)

        session.begin()
        let warmed = await eventually {
            session.chatList.loadState == .loaded && session.bots.loadState == .loaded && session.settings.hasLoaded
                && (0..<5).allSatisfy { session.transcripts.contains(SessionKey(id: "s\($0)", profile: nil)) }
        }
        #expect(warmed)
        #expect(session.chatList.sessions.count == 7)
        #expect(session.bots.bots.map(\.name) == ["helper"])
        #expect(session.settings.hermesVersion == "0.22.7")
        #expect(!session.transcripts.contains(SessionKey(id: "s5", profile: nil)), "only the newest five unpinned chats are prefetched")
        #expect(!session.transcripts.contains(SessionKey(id: "s6", profile: nil)))
        await session.end()
    }

    @Test("prefetch covers pinned chats first plus the newest five, and never more than two requests at once")
    func prefetchIsBoundedAndCancelledOnSignOut() async {
        let dashboard = FakeDashboard()
        let gate = AsyncGate()
        dashboard.update {
            $0.sessionsResult = .success(SessionPage(sessions: summaries(12, pinned: [9, 10]), total: 12))
            $0.messagesGate = gate
        }
        let session = makeSession(dashboard: dashboard)
        session.begin()

        #expect(await eventually { gate.waiterCount == 2 })
        await drainMainActor()
        #expect(messageCalls(dashboard).count == 2, "two requests on the wire, the rest wait in the queue")
        #expect(Set(messageCalls(dashboard)) == ["messages(s9)", "messages(s10)"], "pins first")

        await session.end()
        gate.open()
        await drainMainActor()
        await drainMainActor()
        #expect(messageCalls(dashboard).count == 2, "nothing further is requested after sign-out")
        #expect((0..<12).allSatisfy { !session.transcripts.contains(SessionKey(id: "s\($0)", profile: nil)) }, "answers that arrive after sign-out are dropped")
    }

    @Test("the prefetch candidates are the pinned rows then the newest unpinned ones")
    func candidates() {
        let all = summaries(20, pinned: [15, 16])
        let ids = HistoryPrefetcher.candidates(in: all).map(\.id)
        #expect(ids == ["s15", "s16", "s0", "s1", "s2", "s3", "s4"])
    }

    // MARK: Transcript cache

    @Test("the cache keeps the most recently used chats and drops the least recently used")
    func cacheIsLeastRecentlyUsed() {
        let cache = TranscriptCache(capacity: 3)
        func key(_ id: String, _ profile: String? = nil) -> SessionKey { SessionKey(id: id, profile: profile) }
        for id in ["a", "b", "c"] { cache.store(Fixture.history(), for: key(id)) }
        _ = cache.history(for: key("a"))  // a is now the newest
        cache.store(Fixture.history(), for: key("d"))
        #expect(cache.contains(key("a")) && cache.contains(key("c")) && cache.contains(key("d")))
        #expect(!cache.contains(key("b")))
    }

    @Test("chats with the same id in different profiles are cached apart; \"default\" is the unscoped profile")
    func cacheIsPerProfile() {
        let cache = TranscriptCache()
        cache.store(Fixture.history(), for: SessionKey(id: "s", profile: "scout"))
        #expect(!cache.contains(SessionKey(id: "s", profile: nil)))
        #expect(cache.contains(SessionKey(id: "s", profile: "scout")))
        cache.store(Fixture.history(), for: SessionKey(id: "d", profile: "default"))
        #expect(cache.contains(SessionKey(id: "d", profile: nil)))
    }

    // MARK: Opening a chat

    @Test("a cached chat opens with its history, ready, in the first frame — before anything runs")
    func cachedChatIsCompleteImmediately() {
        let model = makeChat(target: .session(Fixture.summary()), history: Fixture.history()).model
        #expect(model.phase == .ready)
        #expect(model.transcript.userTexts == ["List two fruits"])
        #expect(model.transcript.assistantTexts == ["Apple and pear."])
        #expect(!model.presentation.allRows.isEmpty)
        #expect(model.presentation.windowAnchorID != nil, "the window is pinned, so the first layout shows the end")
        #expect(model.presentation.freshIDs.isEmpty, "the cached rows just appear")
        #expect(model.title == "List two fruits", "the navigation title is known before the first frame")
        #expect(model.modelSubtitle == "Opus 4.6")
    }

    @Test("an uncached chat shows the loading phase with the chrome (title, model) already set")
    func uncachedChatHasChromeAndLoadingPhase() {
        let model = makeChat(target: .session(Fixture.summary()), history: nil).model
        #expect(model.phase == .loading)
        #expect(model.title == "List two fruits")
        #expect(model.modelSubtitle == "Opus 4.6")
    }

    @Test("a new chat starts with the account's default model as its subtitle")
    func newChatSubtitle() {
        let model = makeChat(target: .newChat(profile: nil), history: nil, fallbackModel: "anthropic/claude-opus-4.6").model
        #expect(model.modelSubtitle == "Opus 4.6")
        #expect(model.phase == .ready)
    }

    @Test("a cached chat is revalidated once it attaches: fresh rows replace the cached ones and refill the cache")
    func cachedChatRevalidates() async {
        let dashboard = FakeDashboard()
        let fresh = Fixture.history() + [
            RawMessage(rowID: 3, role: .user, content: "and a third", timestamp: Date(timeIntervalSince1970: 3)),
            RawMessage(rowID: 4, role: .assistant, content: "Cherry.", timestamp: Date(timeIntervalSince1970: 4)),
        ]
        dashboard.update { $0.messagesResult = .success(fresh) }
        let (model, context) = makeChat(target: .session(Fixture.summary()), history: Fixture.history(), dashboard: dashboard)

        #expect(model.transcript.userTexts == ["List two fruits"])
        let task = Task { await model.run() }
        defer { task.cancel() }
        #expect(await eventually { model.transcript.userTexts.count == 2 })
        #expect(model.phase == .ready, "never went back to loading")
        #expect(context.transcripts.history(for: SessionKey(id: "s1", profile: nil))?.rows.count == 4, "the cache holds the fresh copy")
    }

    @Test("an uncached chat fetches its history while the socket resumes the session (one latency, not two)")
    func historyAndResumeOverlap() async {
        let dashboard = FakeDashboard()
        let gateway = FakeGateway()
        let gate = AsyncGate()
        dashboard.update { $0.messagesResult = .success(Fixture.history()) }
        gateway.update { $0.resumeGate = gate }
        let model = makeChat(target: .session(Fixture.summary()), history: nil, dashboard: dashboard, gateway: gateway).model
        let task = Task { await model.run() }
        defer { task.cancel() }

        #expect(await eventually { gate.waiterCount == 1 }, "the resume is parked")
        #expect(await eventually { messageCalls(dashboard) == ["messages(s1)"] }, "the history was requested meanwhile")
        #expect(model.phase == .loading)
        gate.open()
        #expect(await eventually { model.phase == .ready })
        #expect(messageCalls(dashboard).count == 1, "a settled history is not read twice")
    }

    @Test("a history that ends mid-turn is read again once the socket delivers events")
    func midTurnHistoryIsReread() async {
        let dashboard = FakeDashboard()
        let midTurn = [RawMessage(rowID: 1, role: .user, content: "still working", timestamp: Date(timeIntervalSince1970: 1))]
        dashboard.update { $0.messagesResult = .success(midTurn) }
        let model = makeChat(target: .session(Fixture.summary()), history: nil, dashboard: dashboard).model
        let task = Task { await model.run() }
        defer { task.cancel() }
        #expect(await eventually { model.phase == .ready })
        #expect(messageCalls(dashboard).count == 2)
    }

    @Test("a chat changed by live events drops its cached copy when the screen goes away: the next open fetches a fresh one")
    func staleAfterLiveEvents() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        let key = SessionKey(id: "s1", profile: nil)
        await harness.start()
        #expect(harness.context.transcripts.contains(key), "the fetched copy is cached")
        harness.emit(.messageDelta(text: "x", segment: nil, turnID: nil), runtimeID: "rt-s1")
        _ = await eventually { harness.model.eventCount == 1 }
        harness.stop()
        #expect(await eventually { !harness.context.transcripts.contains(key) })
    }

    @Test("a pushed chat screen creates exactly one model however often its view is rebuilt")
    func holderCreatesOnce() {
        let holder = ChatModelHolder()
        var created = 0
        func make() -> ChatViewModel {
            created += 1
            return makeChat(target: .session(Fixture.summary()), history: nil).model
        }
        let first = holder.model(make: make)
        for _ in 0..<5 { #expect(holder.model(make: make) === first) }
        #expect(created == 1)
    }

    @Test("makeChatViewModel hands the cached transcript to the model and feeds the cache back")
    func sessionBuildsModelsFromTheCache() async {
        let dashboard = FakeDashboard()
        let session = makeSession(dashboard: dashboard)
        let target = ChatTarget.session(Fixture.summary(id: "cached"))
        let cold = session.makeChatViewModel(for: target)
        #expect(cold.phase == .loading)

        let key = SessionKey(id: "cached", profile: nil)
        session.transcripts.store(Fixture.history(), for: key)
        let warm = session.makeChatViewModel(for: target)
        #expect(warm.phase == .ready)
        #expect(warm.transcript.userTexts == ["List two fruits"])

        // Once it attaches, the fetched copy refills the cache.
        dashboard.update { $0.messagesResult = .success(Fixture.history() + Fixture.history()) }
        let task = Task { await warm.run() }
        defer { task.cancel() }
        #expect(await eventually { session.transcripts.history(for: key)?.rows.count == 4 })

        // The same stored id in another agent's profile is another chat.
        let other = session.makeChatViewModel(for: .session(Fixture.summary(id: "cached", profile: "scout")))
        #expect(other.phase == .loading)
    }

    // MARK: Tabs

    @Test("settings keep their values while a stale refresh runs, and a fresh one is not repeated")
    func settingsRevalidation() async {
        let dashboard = FakeDashboard()
        var clock = Date(timeIntervalSince1970: 1_000)
        let model = SettingsViewModel(
            account: FakeAuth.account, dashboard: dashboard, preferences: Preferences(defaults: TestDefaults.make()),
            catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral(), now: { clock }, staleAfter: 30, signOut: {}
        )
        #expect(!model.hasLoaded)
        #expect(!model.isIdentityKnown || FakeAuth.account.displayName != nil)
        await model.load()
        #expect(model.hasLoaded)
        let loads = dashboard.calls.filter { $0 == "status" }.count

        clock = clock.addingTimeInterval(10)
        await model.revalidate()
        #expect(dashboard.calls.filter { $0 == "status" }.count == loads, "fresh values are not fetched again")

        clock = clock.addingTimeInterval(60)
        dashboard.update { $0.statusResult = .failure(DashboardError.unreachable("down")) }
        await model.revalidate()
        #expect(dashboard.calls.filter { $0 == "status" }.count == loads + 1)
        #expect(model.hermesVersion == "0.22.7", "a failed refresh keeps what is shown")
    }

    @Test("two overlapping settings loads share one set of requests")
    func settingsLoadIsSingleFlight() async {
        let dashboard = FakeDashboard()
        let model = SettingsViewModel(
            account: FakeAuth.account, dashboard: dashboard, preferences: Preferences(defaults: TestDefaults.make()),
            catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral(), signOut: {}
        )
        async let first: Void = model.load()
        async let second: Void = model.load()
        _ = await (first, second)
        #expect(dashboard.calls.filter { $0 == "status" }.count == 1)
    }

    @Test("the chat list shows cached rows on re-appearing and refreshes silently only when stale or failed")
    func chatListRevalidation() async {
        let dashboard = FakeDashboard()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: summaries(2), total: 2)) }
        var clock = testNow
        var configuration = ChatListViewModel.Configuration()
        configuration.staleAfter = 10
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: FakeGateway(), pins: .isolated(), configuration: configuration, sleep: noSleep, now: { clock }
        )
        var loaded = 0
        model.onSessionsLoaded = { _ in loaded += 1 }
        await model.revalidate()
        #expect(model.sessions.count == 2 && loaded == 1)

        await model.revalidate()
        #expect(loaded == 1, "just loaded: the screen appearing again does not refetch")

        clock = clock.addingTimeInterval(11)
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: summaries(3), total: 3)) }
        await model.revalidate()
        #expect(model.sessions.count == 3 && loaded == 2)
        #expect(model.toast == nil)
    }

    @Test("a failed first load of the bots is retried when the tab appears")
    func botsRetryOnAppear() async {
        let gateway = FakeGateway()
        gateway.update { $0.listBotsError = GatewayError.notConnected }
        let model = BotsViewModel(gateway: gateway, sleep: noSleep)
        await model.loadIfNeeded()
        #expect(model.loadState == .failed("Couldn't load bots"))

        gateway.update {
            $0.listBotsError = nil
            $0.bots = [Fixture.bot(name: "helper")]
        }
        await model.revalidate()
        #expect(model.loadState == .loaded)
        #expect(model.bots.map(\.name) == ["helper"])
    }

    // MARK: Thumbnails

    @Test("a thumbnail knows its proportions from the image header before anything is decoded")
    func knownSizeFromLocalBytes() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20), format: .init())
        let data = renderer.pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let size = try #require(MediaImageLoader.pixelSize(ofImageData: data))
        #expect(size.width / size.height == 2)
        #expect(MediaImageLoader.pixelSize(ofImageData: Data([1, 2, 3])) == nil)
        let loader = MediaImageLoader(dashboard: FakeDashboard())
        let attachment = MessageAttachment(kind: .image, path: "/p.png", name: "p.png", localPreview: data)
        #expect(loader.knownSize(of: attachment)?.width == size.width)
        #expect(loader.knownSize(of: MessageAttachment(kind: .image, path: "/remote.png", name: "r")) == nil)
    }

    @Test("Copy, Save and Share read the picture's own bytes: the local copy first, else the host's")
    func originalDataPrefersTheLocalCopy() async {
        let dashboard = FakeDashboard()
        dashboard.update { $0.mediaResult = .success(Data([9, 9])) }
        let loader = MediaImageLoader(dashboard: dashboard)
        let local = MessageAttachment(kind: .image, path: "/a.png", name: "a.png", localPreview: Data([1, 2, 3]))
        #expect(await loader.originalData(for: local) == Data([1, 2, 3]))
        #expect(await loader.originalData(for: MessageAttachment(kind: .image, path: "/b.png", name: "b.png")) == Data([9, 9]))
        dashboard.update { $0.mediaResult = .failure(URLError(.notConnectedToInternet)) }
        #expect(await loader.originalData(for: MessageAttachment(kind: .image, path: "/c.png", name: "c.png")) == nil)
    }

    @Test("a shared picture is named like the attachment, with the extension of its real format")
    func sharedImageFileName() {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4), format: .init()).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        #expect(SharedImage.fileName(for: MessageAttachment(kind: .image, path: "/x", name: "photo.jpeg"), data: png) == "photo.png")
        #expect(SharedImage.fileName(for: MessageAttachment(kind: .image, path: "/x", name: "photo"), data: png) == "photo.png")
        #expect(SharedImage.fileName(for: MessageAttachment(kind: .image, path: "/x", name: "raw.bin"), data: Data([1, 2])) == "raw.bin")
    }
}
