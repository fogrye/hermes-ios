import Foundation
import HermesCore
import Synchronization
@testable import HermesVoice

/// Manual time: `sleep` suspends until `advance` moves the clock past its deadline.
final class LiveManualClock: Sendable {
    private struct Sleeper {
        let id: UUID
        let deadline: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var elapsed: Duration = .zero
        var sleepers: [Sleeper] = []
        var cancelled: Set<UUID> = []
    }

    private let origin = ContinuousClock.now
    private let state = Mutex(State())

    var sleep: VoiceSleep { { [self] duration in try await self.sleepFor(duration) } }
    var now: VoiceClock { { [self] in origin + state.withLock { $0.elapsed } } }

    private func sleepFor(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let wasCancelled = state.withLock { state -> Bool in
                    if state.cancelled.remove(id) != nil { return true }
                    state.sleepers.append(Sleeper(id: id, deadline: state.elapsed + duration, continuation: continuation))
                    return false
                }
                if wasCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else {
                    state.cancelled.insert(id)
                    return nil
                }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Runs every sleeper due within `duration` in deadline order, letting woken tasks run in between.
    @MainActor
    func advance(by duration: Duration) async {
        await settle()
        let target = state.withLock { $0.elapsed + duration }
        while true {
            let due = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.indices.min(by: { state.sleepers[$0].deadline < state.sleepers[$1].deadline }),
                      state.sleepers[index].deadline <= target else { return nil }
                let sleeper = state.sleepers.remove(at: index)
                state.elapsed = max(state.elapsed, sleeper.deadline)
                return sleeper
            }
            guard let due else { break }
            due.continuation.resume()
            await settle()
        }
        state.withLock { $0.elapsed = target }
    }

    @MainActor
    func settle() async {
        for _ in 0..<300 { await Task.yield() }
    }
}

struct LiveTestError: LocalizedError {
    var errorDescription: String?
}

@MainActor
final class LiveFakePeer: LiveVoicePeer {
    var onMessage: (@MainActor (String) -> Void)?
    var onDisconnected: (@MainActor () -> Void)?
    var onAudioPaused: (@MainActor (Bool) -> Void)?
    var onSpeakingChanged: (@MainActor (Bool) -> Void)?
    var onLevels: (@MainActor (Float, Float) -> Void)?
    var offer = "v=0\r\n"
    var offerError: (any Error)?
    var answerError: (any Error)?
    var sendResult = true
    private(set) var sent: [String] = []
    private(set) var answers: [String] = []
    private(set) var micEnabled: [Bool] = []
    private(set) var closeCount = 0

    func makeOffer() async throws -> String {
        if let offerError { throw offerError }
        return offer
    }

    func acceptAnswer(_ sdp: String) async throws {
        if let answerError { throw answerError }
        answers.append(sdp)
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        sent.append(text)
        return sendResult
    }

    func setMicrophoneEnabled(_ enabled: Bool) { micEnabled.append(enabled) }
    func close() { closeCount += 1 }

    /// Sent events of one type, decoded.
    func sent(type: String) -> [[String: Any]] {
        sent.compactMap { raw in
            guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                  object["type"] as? String == type else { return nil }
            return object
        }
    }

    func receive(_ json: String) { onMessage?(json) }

    func receiveTranscript(user: Bool, _ text: String, start: Int = 0, end: Int = 0) {
        let type = user ? "session.input_transcript.delta" : "session.output_transcript.delta"
        let object: [String: Any] = ["type": type, "delta": text, "start_ms": start, "end_ms": end]
        receive(Self.json(object))
    }

    func receiveDelegation(_ id: String = "d1") {
        receive(Self.json(["type": "session.delegation.created", "delegation": ["id": id, "type": "x", "target": "hermes"]]))
    }

    static func json(_ object: [String: Any]) -> String {
        (String(bytes: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), encoding: .utf8) ?? "")
    }
}

@MainActor
final class LiveFakeHost: VoiceTurnHosting {
    var isTurnRunning = false
    var isConnected = true
    var pendingInput: VoicePendingInput = .none
    var pendingApproval: VoiceApprovalPrompt?
    private(set) var approvalAnswers: [(choice: ApprovalChoice, requestID: String)] = []
    var segments: [VoiceReplySegment] = []
    var toolLabel: String?
    var seed: [VoiceLiveHistoryMessage] = []
    var submitError: (any Error)?
    private(set) var submits: [(text: String, origin: PromptOrigin)] = []
    private(set) var interruptCount = 0
    private(set) var parked: [String] = []
    /// Events in call order, to check interrupt-before-submit.
    var calls: [String] = []

    func replySegments() -> [VoiceReplySegment] { segments }

    func answerApproval(_ choice: ApprovalChoice, requestID: String) -> Bool {
        guard pendingApproval?.id == requestID else { return false }
        approvalAnswers.append((choice, requestID))
        pendingApproval = nil
        pendingInput = .none
        return true
    }
    func activeToolLabel() -> String? { toolLabel }

    func submit(_ text: String, origin: PromptOrigin) async throws {
        calls.append("submit")
        submits.append((text, origin))
        if let submitError { throw submitError }
    }

    func interrupt() async {
        calls.append("interrupt")
        interruptCount += 1
    }

    func park(_ text: String) { parked.append(text) }
    func liveSeedHistory() -> [VoiceLiveHistoryMessage] { seed }
}

actor LiveFakeService: VoiceServicing {
    struct Created: Sendable {
        var sdpOffer: String
        var history: [VoiceLiveHistoryMessage]
        var profile: String?
    }

    var created: [Created] = []
    var answerSDP = "answer-sdp"
    var failure: LiveTestError?
    var geminiRequests: [GeminiLiveSessionRequest] = []
    var geminiGreeting = ""

    func setFailure(_ failure: LiveTestError?) { self.failure = failure }
    func setGeminiGreeting(_ greeting: String) { geminiGreeting = greeting }

    func createGeminiLiveSession(_ request: GeminiLiveSessionRequest, profile: String?) async throws -> GeminiLiveGrant {
        geminiRequests.append(request)
        if let failure { throw failure }
        return GeminiLiveGrant(
            token: "auth_tokens/t\(geminiRequests.count)", webSocketURL: URL(string: "wss://gemini.test/ws")!,
            model: request.model ?? "gemini-live", voice: "Kore", greeting: geminiGreeting, resumed: request.resumeHandle != nil
        )
    }

    func createVoiceLiveSession(sdpOffer: String, history: [VoiceLiveHistoryMessage], profile: String?) async throws -> VoiceLiveAnswer {
        created.append(Created(sdpOffer: sdpOffer, history: history, profile: profile))
        if let failure { throw failure }
        return VoiceLiveAnswer(sessionID: "s1", sdp: answerSDP)
    }

    func voiceSocketRequest(_ kind: VoiceSocketKind, profile: String?) async throws -> URLRequest {
        throw LiveTestError(errorDescription: "unused")
    }

    func speak(text: String, profile: String?) async throws -> SpokenAudio {
        throw LiveTestError(errorDescription: "unused")
    }

    func setSpeechLease(_ lease: String, active: Bool, profile: String?) async throws {}
    func setTranscriptionLease(_ lease: String, active: Bool, profile: String?) async throws {}

    func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus {
        VoiceLiveStatus(mode: .gptLive, available: true, reason: nil, model: "", voice: "")
    }

    func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases { .builtIn }
}

/// Collects a conversation's session events.
@MainActor
final class LiveEventLog {
    private(set) var events: [VoiceSessionEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<VoiceSessionEvent>) {
        task = Task { [weak self] in
            for await event in stream { self?.events.append(event) }
        }
    }

    var ended: [VoiceEndReason] {
        events.compactMap { if case .ended(let reason) = $0 { reason } else { nil } }
    }

    var notices: [String] {
        events.compactMap { if case .notice(let text) = $0 { text } else { nil } }
    }
}

/// A conversation wired to fakes and manual time.
@MainActor
struct LiveRig {
    let clock = LiveManualClock()
    let host = LiveFakeHost()
    let peer = LiveFakePeer()
    let service = LiveFakeService()
    let conversation: LiveVoiceConversation
    let log: LiveEventLog

    init(options: VoiceOptions = VoiceOptions()) {
        conversation = LiveVoiceConversation(
            host: host, transport: GPTLiveTransport(peer: peer, service: service, profile: options.profile), options: options,
            sleep: clock.sleep, now: clock.now
        )
        log = LiveEventLog(conversation.events())
    }

    /// Starts the session and lets pending tasks run.
    func started() async -> Self {
        await conversation.start()
        await clock.settle()
        return self
    }
}
