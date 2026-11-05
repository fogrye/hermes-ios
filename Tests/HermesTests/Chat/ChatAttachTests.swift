import Foundation
import HermesChat
import HermesCore
import Synchronization
import Testing
@testable import Hermes

/// Forwards to a `FakeGateway`, but `resumeSession` waits until the test opens the gate.
private final class GatedResumeGateway: GatewayServicing {
    let inner = FakeGateway()
    private let gate = Mutex((isOpen: false, waiters: [CheckedContinuation<Void, Never>]()))

    func openGate() {
        let waiters = gate.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }

    func resumeSession(storedID: String, profile: String?) async throws -> LiveSession {
        await withCheckedContinuation { continuation in
            let resumeNow = gate.withLock { state -> Bool in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return try await inner.resumeSession(storedID: storedID, profile: profile)
    }

    func start() async { await inner.start() }
    func stop() async { await inner.stop() }
    func connectionStates() -> AsyncStream<GatewayConnectionState> { inner.connectionStates() }
    func events() -> AsyncStream<GatewayEvent> { inner.events() }
    func serverRequests() -> AsyncStream<ServerRequest> { inner.serverRequests() }
    func createSession(profile: String?, title: String?, hidden: Bool) async throws -> LiveSession {
        try await inner.createSession(profile: profile, title: title, hidden: hidden)
    }
    func submit(runtimeID: String, text: String) async throws -> SubmitReceipt { try await inner.submit(runtimeID: runtimeID, text: text) }
    func interrupt(runtimeID: String) async throws { try await inner.interrupt(runtimeID: runtimeID) }
    func attachImage(runtimeID: String, data: Data, filename: String) async throws -> AttachedImage {
        try await inner.attachImage(runtimeID: runtimeID, data: data, filename: filename)
    }
    func detachImage(runtimeID: String, path: String) async throws { try await inner.detachImage(runtimeID: runtimeID, path: path) }
    func attachFile(runtimeID: String, data: Data, mimeType: String, filename: String) async throws -> AttachedFile {
        try await inner.attachFile(runtimeID: runtimeID, data: data, mimeType: mimeType, filename: filename)
    }
    func answer(_ request: ApprovalRequest, choice: ApprovalChoice) async throws { try await inner.answer(request, choice: choice) }
    func answer(_ request: ClarifyRequest, answers: [String: String]?) async throws { try await inner.answer(request, answers: answers) }
    func listBots() async throws -> [BotProfile] { try await inner.listBots() }
    func botAvatar(profile: String) async throws -> Data? { try await inner.botAvatar(profile: profile) }
}

private extension GatedResumeGateway {
    /// True once `resumeSession` is suspended at the gate (the chat is mid-attach).
    var isWaitingForResume: Bool { gate.withLock { !$0.waiters.isEmpty } }
}

@MainActor
@Suite("ChatViewModel attach")
struct ChatAttachTests {
    @Test("events that arrive before the resume response is adopted are replayed, not dropped")
    func eventsDuringResumeAreReplayed() async {
        let gateway = GatedResumeGateway()
        let dashboard = FakeDashboard()
        dashboard.update { $0.messagesResult = .success(Fixture.history()) }
        let preferences = Preferences(defaults: UserDefaults(suiteName: "hermes.tests.\(UUID().uuidString)")!)
        let recorder = FakeVoiceRecorder()
        let model = ChatViewModel(
            target: .session(Fixture.summary()), dashboard: dashboard, gateway: gateway, preferences: preferences,
            makeRecorder: { recorder }, makeTranscriber: { FakeTranscriber(result: .success("")) },
            haptics: .none, sleep: { _ in }
        )
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(await eventually { gateway.inner.hasEventSubscribers && gateway.isWaitingForResume })

        // The server already streams for runtime "rt-s1" while session.resume is still in flight.
        gateway.inner.emit(GatewayEvent(sessionID: "rt-s1", seq: 1, kind: .messageStart(turnID: "t")))
        gateway.inner.emit(GatewayEvent(sessionID: "rt-s1", seq: 2, kind: .messageDelta(text: "early words", segment: 0, turnID: "t")))
        gateway.inner.emit(GatewayEvent(sessionID: "rt-other", seq: 3, kind: .messageDelta(text: "not mine", segment: 0, turnID: "t")))
        for _ in 0..<100 { await Task.yield() }
        #expect(model.transcript.items.isEmpty, "nothing applies before the transcript is loaded")

        gateway.openGate()
        #expect(await eventually { model.transcript.assistantTexts.contains("early words") })
        #expect(model.isRunning)
        #expect(model.transcript.userTexts == ["List two fruits"], "history is still there")
        #expect(!model.transcript.assistantTexts.contains("not mine"))
    }

    @Test("a resumed idle session never shows a spinner for a dangling tool call")
    func idleResumeSettlesRunningTools() async {
        let dangling = RawMessage(
            rowID: 2, role: .assistant, content: "",
            toolCalls: [RawToolCall(id: "call-1", name: "terminal", arguments: "{\"command\":\"sleep 100\"}")],
            timestamp: Date(timeIntervalSince1970: 2)
        )
        let harness = ChatHarness(
            target: .session(Fixture.summary()),
            history: [RawMessage(rowID: 1, role: .user, content: "go", timestamp: Date(timeIntervalSince1970: 1)), dangling]
        )
        await harness.start()
        defer { harness.stop() }

        #expect(!harness.model.isRunning)
        let running = harness.model.transcript.items.contains { item in
            if case let .tool(tool) = item { tool.status == .running } else { false }
        }
        #expect(!running)
    }

    @Test("after a (re)attach the server's open requests replace the local cards")
    func openRequestsReplaceLocalCards() async {
        let open = ServerRequest.approval(Fixture.approval(id: "srq-open", session: "rt-s1"))
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeOpenRequests = [open] }
        }
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.transcript.pendingRequests.map(\.id) == ["srq-open"])

        // A card the server no longer waits for disappears on the next attach.
        harness.gateway.request(.approval(Fixture.approval(id: "srq-stale", session: "rt-s1")))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 2 })
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-open"] })
    }

    @Test("approval.cancelled names the approval queue's id, and an empty list withdraws every approval")
    func approvalCancelledByQueueID() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        func approval(_ id: String, queueID: String) -> ServerRequest {
            .approval(ApprovalRequest(
                id: id, sessionID: "rt-s1", command: "ls", description: "d", choices: [.once, .deny], toolName: nil,
                approvalRequestID: queueID
            ))
        }
        harness.gateway.request(approval("srq-a", queueID: "q-a"))
        harness.gateway.request(approval("srq-b", queueID: "q-b"))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 2 })

        harness.emit(.approvalCancelled(requestIDs: ["q-a"]), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-b"] })

        harness.emit(.approvalCancelled(requestIDs: []), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
    }
}
