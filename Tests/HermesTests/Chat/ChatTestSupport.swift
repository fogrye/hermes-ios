import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

extension TranscriptCache {
    /// Stores `rows` the way the app does: together with their projection.
    func store(_ rows: [RawMessage], for key: SessionKey) {
        store(rows, projection: ProjectedHistory(rows: rows), for: key)
    }
}

extension ChatSessionContext {
    /// A context of fresh in-memory stores (own `UserDefaults` suite) for one test.
    @MainActor
    static func testing(
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        drafts: ChatDraftStore = ChatDraftStore(),
        transcripts: TranscriptCache = TranscriptCache(),
        modelSnapshots: ModelSnapshotStore? = nil,
        sessionCreated: @escaping () -> Void = {},
        roster: [BotProfile] = [],
        knownSession: @escaping @MainActor (SessionKey) -> SessionSummary? = { _ in nil },
        markRead: @escaping @MainActor (SessionKey) async -> Bool = { _ in true },
        deleteSession: @escaping @MainActor (SessionKey) -> Void = { _ in },
        positions: TranscriptPositionStore = TranscriptPositionStore(),
        refetchTranscript: @escaping @MainActor (SessionKey) -> Void = { _ in },
        voice: VoiceSessionCoordinator? = nil,
        ownSession: @escaping @MainActor (String) -> Void = { _ in },
        messageSent: @escaping @MainActor (String) -> Void = { _ in },
        uploadFailed: @escaping @MainActor (UploadFailure) -> Void = { _ in }
    ) -> ChatSessionContext {
        let defaults = TestDefaults.make(prefix: "hermes.tests")
        let server = "http://127.0.0.1:1"
        var context = ChatSessionContext(
            drafts: drafts,
            pins: LocalPinStore(server: server, defaults: defaults),
            awaitingInput: AwaitingInput(gateway: gateway),
            transcripts: transcripts,
            catalog: ModelCatalog(dashboard: dashboard),
            modelFilter: ModelFilterStore(server: server, defaults: defaults),
            modelSnapshots: modelSnapshots ?? ModelSnapshotStore(server: server, defaults: defaults),
            sessionCreated: sessionCreated,
            roster: { roster },
            knownSession: knownSession,
            markRead: markRead,
            deleteSession: deleteSession,
            positions: positions,
            refetchTranscript: refetchTranscript
        )
        context.voice = voice
        context.ownSession = ownSession
        context.messageSent = messageSent
        context.uploadFailed = uploadFailed
        return context
    }
}

/// Counts how often a chat reported creating its session.
final class SessionCreations {
    var count = 0
}

/// The chats a screen asked the list to delete.
final class DeletedChats {
    var keys: [SessionKey] = []
}

/// The chats a screen reported as started or written into from this phone.
final class OwnedSessions {
    var ids: [String] = []
}

/// The chats whose saved copy a screen dropped and asked to have fetched again (`ChatSessionContext.refetchTranscript`).
final class RefetchedChats {
    var keys: [SessionKey] = []
}

/// What the chat list says of the chat under test, and the reads the chat reported: a read that succeeds puts the row's dot
/// out as the list does (`ChatListViewModel.markRead`).
@MainActor
final class ReadMarks {
    /// The list's row; `nil` when the list has not loaded the chat.
    var row: SessionSummary?
    var keys: [SessionKey] = []
    var succeeds = true

    func markRead(_ key: SessionKey) -> Bool {
        keys.append(key)
        if succeeds { row?.unread = false }
        return succeeds
    }
}

/// A chat view model wired to scriptable fakes, already running (subscribed and attached).
@MainActor
final class ChatHarness {
    let dashboard = FakeDashboard()
    let gateway = FakeGateway()
    let recorder = FakeVoiceRecorder()
    let preferences: Preferences
    let context: ChatSessionContext
    let model: ChatViewModel
    private let creations: SessionCreations
    /// The chats this screen handed to the list for deletion (`ChatViewModel.requestDelete()`).
    let deletedChats = DeletedChats()
    /// The chats whose saved copy this screen dropped on leaving and asked to have fetched again.
    let refetchedChats = RefetchedChats()
    /// What the list says of the chat and the reads the chat reported.
    let readMarks = ReadMarks()
    /// The stored session ids the chat reported as written from this phone (`ChatSessionContext.ownSession`), in order.
    let ownedSessions = OwnedSessions()
    /// One entry per message the chat said left this phone (`ChatSessionContext.messageSent`), in order.
    let sentMessages = OwnedSessions()
    /// The voice coordinator and its fakes, when the harness was built with `voice: true`.
    let voiceRig: VoiceRig?
    private var runTask: Task<Void, Never>?
    private var seq = 0

    /// How often the chat reported that it created its session.
    var sessionsCreated: Int { creations.count }

    /// `cached`: the stored transcript the chat shows in its first frame; `history`: what the server returns.
    init(
        target: ChatTarget,
        history: [RawMessage] = [],
        cached: [RawMessage]? = nil,
        transcriber: SpeechTranscribing = FakeTranscriber(result: .success("")),
        drafts: ChatDraftStore = ChatDraftStore(),
        modelSnapshots: ModelSnapshotStore? = nil,
        fallbackModel: String? = nil,
        fallbackProvider: String? = nil,
        configure: (FakeDashboard, FakeGateway) -> Void = { _, _ in },
        roster: [BotProfile] = [],
        knownSession: @escaping @MainActor (SessionKey) -> SessionSummary? = { _ in nil },
        positions: TranscriptPositionStore = TranscriptPositionStore(),
        listedUnread: Bool? = nil,
        sleep: @escaping Sleep = { _ in },
        voice: Bool = false,
        uploadFailed: @escaping @MainActor (UploadFailure) -> Void = { _ in }
    ) {
        preferences = Preferences(defaults: TestDefaults.make(prefix: "hermes.tests"))
        voiceRig = voice ? VoiceRig(dashboard: dashboard, preferences: preferences) : nil
        dashboard.update { $0.messagesResult = .success(history) }
        configure(dashboard, gateway)
        let recorder = recorder
        let transcripts = TranscriptCache()
        if let cached, let stored = target.storedID {
            transcripts.store(cached, for: SessionKey(id: stored, profile: target.profile))
        }
        let counter = SessionCreations()
        creations = counter
        context = .testing(
            dashboard: dashboard, gateway: gateway, drafts: drafts, transcripts: transcripts,
            modelSnapshots: modelSnapshots, sessionCreated: { counter.count += 1 }, roster: roster,
            knownSession: { [readMarks] key in knownSession(key) ?? readMarks.row },
            markRead: { [readMarks] key in readMarks.markRead(key) },
            deleteSession: { [deletedChats] key in deletedChats.keys.append(key) },
            positions: positions,
            refetchTranscript: { [refetchedChats] key in refetchedChats.keys.append(key) },
            voice: voiceRig?.coordinator,
            ownSession: { [ownedSessions] id in ownedSessions.ids.append(id) },
            messageSent: { [sentMessages] id in sentMessages.ids.append(id) },
            uploadFailed: uploadFailed
        )
        readMarks.row = listedUnread.flatMap { unread in
            target.storedID.map { SessionSummary(id: $0, unread: unread, profile: target.profile) }
        }
        model = ChatViewModel(
            target: target, dashboard: dashboard, gateway: gateway, preferences: preferences, context: context,
            makeRecorder: { recorder }, makeTranscriber: { transcriber }, fallbackModel: fallbackModel,
            fallbackProvider: fallbackProvider, haptics: .none, sleep: sleep
        )
    }

    /// Starts `run()` without waiting for anything (for tests that gate the open on purpose).
    func begin() {
        runTask = Task { [model] in await model.run() }
    }

    /// Starts `run()` and waits until the gateway sees the subscription, the socket state was processed and the
    /// open attempt has settled.
    func start(expecting phase: ChatViewModel.Phase = .ready) async {
        begin()
        let reached = await eventually {
            gateway.hasEventSubscribers && model.connection == .connected && model.phase == phase
        }
        #expect(reached, "chat never reached phase \(phase)")
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
    }

    /// Emits an event for `runtimeID` (defaults to the session this harness resumed/created most recently).
    func emit(_ kind: GatewayEvent.Kind, runtimeID: String) {
        seq += 1
        gateway.emit(GatewayEvent(sessionID: runtimeID, seq: seq, kind: kind))
    }

    func waitForCall(_ prefix: String) async -> Bool {
        await eventually { gateway.calls.contains { $0.hasPrefix(prefix) } }
    }

    /// The gateway calls that belong to sending: the session's own read-only warm-up (context meter, goal) runs
    /// concurrently and lands anywhere in `calls`, so ordering assertions look at this view.
    var sendCalls: [String] {
        gateway.calls.filter { !$0.hasPrefix("contextBreakdown(") && !$0.hasPrefix("sessionControl(") }
    }
}

enum Fixture {
    static func summary(
        id: String = "s1", title: String? = "List two fruits", pinned: Bool = false, profile: String? = nil
    ) -> SessionSummary {
        SessionSummary(id: id, title: title, pinned: pinned, model: "anthropic/claude-opus-4.6", profile: profile)
    }

    static func bot(name: String = "researcher", canonical: String? = nil) -> BotProfile {
        BotProfile(
            name: name, model: "m",
            canonicalSession: canonical.map { BotSessionRef(id: $0, title: "Bot Chat") }
        )
    }

    static func history() -> [RawMessage] {
        [
            RawMessage(rowID: 1, role: .user, content: "List two fruits", timestamp: Date(timeIntervalSince1970: 1)),
            RawMessage(rowID: 2, role: .assistant, content: "Apple and pear.", timestamp: Date(timeIntervalSince1970: 2)),
        ]
    }

    static func image(_ name: String = "photo.jpg") -> PendingAttachment {
        PendingAttachment(kind: .image, data: Data([1, 2, 3]), filename: name, mimeType: "image/jpeg", thumbnail: Data([9]))
    }

    static func file(_ name: String = "note.txt") -> PendingAttachment {
        PendingAttachment(kind: .file, data: Data("hello".utf8), filename: name, mimeType: "text/plain")
    }

    static func approval(id: String = "srq-1", session: String) -> ApprovalRequest {
        ApprovalRequest(
            id: id, sessionID: session, command: "rm -rf /tmp/x", description: "Delete files",
            choices: [.once, .session, .always, .deny], toolName: "terminal"
        )
    }
}

extension ChatTranscript {
    var userTexts: [String] {
        items.compactMap { if case let .user(message) = $0 { message.text } else { nil } }
    }

    var assistantTexts: [String] {
        items.compactMap { if case let .assistant(message) = $0 { message.text } else { nil } }
    }

    var lastUser: UserMessage? {
        for item in items.reversed() {
            if case let .user(message) = item { return message }
        }
        return nil
    }
}
