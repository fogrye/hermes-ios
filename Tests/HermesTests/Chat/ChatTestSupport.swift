import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// A chat view model wired to scriptable fakes, already running (subscribed and attached).
@MainActor
final class ChatHarness {
    let dashboard = FakeDashboard()
    let gateway = FakeGateway()
    let recorder = FakeVoiceRecorder()
    let preferences: Preferences
    let model: ChatViewModel
    private var runTask: Task<Void, Never>?
    private var seq = 0

    init(
        target: ChatTarget,
        history: [RawMessage] = [],
        transcriber: SpeechTranscribing = FakeTranscriber(result: .success("")),
        drafts: ChatDraftStore = ChatDraftStore(),
        modelSnapshots: ModelSnapshotStore? = nil,
        configure: (FakeDashboard, FakeGateway) -> Void = { _, _ in },
        sleep: @escaping Sleep = { _ in }
    ) {
        let suite = "hermes.tests.\(UUID().uuidString)"
        preferences = Preferences(defaults: UserDefaults(suiteName: suite)!)
        dashboard.update { $0.messagesResult = .success(history) }
        configure(dashboard, gateway)
        let recorder = recorder
        model = ChatViewModel(
            target: target, dashboard: dashboard, gateway: gateway, preferences: preferences,
            makeRecorder: { recorder }, makeTranscriber: { transcriber },
            drafts: drafts, modelSnapshots: modelSnapshots, haptics: .none, sleep: sleep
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
