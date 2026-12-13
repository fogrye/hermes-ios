import Foundation
import HermesCore
import HermesVoice
import ObjectiveC
import Synchronization

@testable import Hermes

/// Scriptable `VoiceServicing`: every call is recorded in `calls`; answers are set through `update`.
final class FakeVoiceService: VoiceServicing {
    struct State {
        var calls: [String] = []
        var status: Result<VoiceLiveStatus, any Error> = .success(VoiceLiveStatus(
            mode: .chained, available: false, reason: nil, model: "", voice: ""
        ))
        var stopPhrases: Result<VoiceStopPhrases, any Error> = .success(.builtIn)
        var speak: Result<SpokenAudio, any Error> = .success(SpokenAudio(data: Data([0, 0]), mimeType: "audio/wav"))
        var answer = VoiceLiveAnswer(sessionID: "live-1", sdp: "v=0\r\n")
        var sessionError: (any Error)?
        /// The history of every `createVoiceLiveSession` call.
        var histories: [[VoiceLiveHistoryMessage]] = []
        var geminiGrant = GeminiLiveGrant(
            token: "auth_tokens/t1", webSocketURL: URL(string: "wss://gemini.test/ws")!, model: "gemini-live", voice: "Kore",
            greeting: "", resumed: false
        )
        /// Every `createGeminiLiveSession` request.
        var geminiRequests: [GeminiLiveSessionRequest] = []
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    /// The server runs GPT-Live (`available`) or has it configured but not usable.
    func serveGPTLive(available: Bool) {
        update {
            $0.status = .success(VoiceLiveStatus(
                mode: .gptLive, available: available, reason: available ? nil : "no key", model: "gpt-live", voice: "alloy"
            ))
        }
    }

    func voiceSocketRequest(_ kind: VoiceSocketKind, profile: String?) async throws -> URLRequest {
        state.withLock { $0.calls.append("socket(\(kind.rawValue))") }
        throw URLError(.cannotConnectToHost)
    }

    func speak(text: String, profile: String?) async throws -> SpokenAudio {
        try state.withLock { state in
            state.calls.append("speak(\(text))")
            return try state.speak.get()
        }
    }

    func setSpeechLease(_ lease: String, active: Bool, profile: String?) async throws {
        state.withLock { $0.calls.append("speechLease(\(active))") }
    }

    func setTranscriptionLease(_ lease: String, active: Bool, profile: String?) async throws {
        state.withLock { $0.calls.append("transcriptionLease(\(active))") }
    }

    func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus {
        try state.withLock { state in
            state.calls.append("voiceLiveStatus")
            return try state.status.get()
        }
    }

    func createVoiceLiveSession(sdpOffer: String, history: [VoiceLiveHistoryMessage], profile: String?) async throws -> VoiceLiveAnswer {
        try state.withLock { state in
            state.calls.append("createVoiceLiveSession")
            state.histories.append(history)
            if let error = state.sessionError { throw error }
            return state.answer
        }
    }

    func createGeminiLiveSession(_ request: GeminiLiveSessionRequest, profile: String?) async throws -> GeminiLiveGrant {
        try state.withLock { state in
            state.calls.append("createGeminiLiveSession")
            state.geminiRequests.append(request)
            if let error = state.sessionError { throw error }
            return state.geminiGrant
        }
    }

    func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases {
        try state.withLock { state in
            state.calls.append("voiceStopPhrases")
            return try state.stopPhrases.get()
        }
    }
}

private let voiceServiceLock = NSLock()

/// A stable, unique address for the association (an interned selector name never moves).
private func voiceServiceKey() -> UnsafeRawPointer {
    UnsafeRawPointer(sel_getName(Selector(("hermesTestsVoiceService"))))
}

/// The fake dashboard is also the voice service of the app under test: one `FakeVoiceService` per dashboard.
extension FakeDashboard: VoiceServicing {
    var voice: FakeVoiceService {
        voiceServiceLock.lock()
        defer { voiceServiceLock.unlock() }
        if let existing = objc_getAssociatedObject(self, voiceServiceKey()) as? FakeVoiceService { return existing }
        let service = FakeVoiceService()
        objc_setAssociatedObject(self, voiceServiceKey(), service, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return service
    }

    func voiceSocketRequest(_ kind: VoiceSocketKind, profile: String?) async throws -> URLRequest {
        try await voice.voiceSocketRequest(kind, profile: profile)
    }

    func speak(text: String, profile: String?) async throws -> SpokenAudio {
        try await voice.speak(text: text, profile: profile)
    }

    func setSpeechLease(_ lease: String, active: Bool, profile: String?) async throws {
        try await voice.setSpeechLease(lease, active: active, profile: profile)
    }

    func setTranscriptionLease(_ lease: String, active: Bool, profile: String?) async throws {
        try await voice.setTranscriptionLease(lease, active: active, profile: profile)
    }

    func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus {
        try await voice.voiceLiveStatus(profile: profile)
    }

    func createVoiceLiveSession(sdpOffer: String, history: [VoiceLiveHistoryMessage], profile: String?) async throws -> VoiceLiveAnswer {
        try await voice.createVoiceLiveSession(sdpOffer: sdpOffer, history: history, profile: profile)
    }

    func createGeminiLiveSession(_ request: GeminiLiveSessionRequest, profile: String?) async throws -> GeminiLiveGrant {
        try await voice.createGeminiLiveSession(request, profile: profile)
    }

    func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases {
        try await voice.voiceStopPhrases(profile: profile)
    }
}

/// `VoiceAudio` without hardware: records what the app asked of it, lets a test play microphone frames and audio events.
@MainActor
final class FakeVoiceAudio: VoiceAudio {
    var startError: (any Error)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var stopPlaybackCount = 0
    private(set) var played: [(pcm: Data, sampleRate: Double)] = []
    private(set) var muted: [Bool] = []
    var isPlaying = false
    private var microphones: [AsyncStream<VoiceMicFrame>.Continuation] = []
    private var eventSinks: [AsyncStream<VoiceAudioEvent>.Continuation] = []

    func start(duplex: VoiceDuplex) async throws {
        startCount += 1
        if let startError { throw startError }
    }

    func stop() { stopCount += 1 }

    func microphone() -> AsyncStream<VoiceMicFrame> {
        let (stream, continuation) = AsyncStream<VoiceMicFrame>.makeStream()
        microphones.append(continuation)
        return stream
    }

    var eventListeners: Int { eventSinks.count }

    func events() -> AsyncStream<VoiceAudioEvent> {
        let (stream, continuation) = AsyncStream<VoiceAudioEvent>.makeStream()
        eventSinks.append(continuation)
        return stream
    }

    func play(_ pcm: Data, sampleRate: Double) { played.append((pcm, sampleRate)) }

    func drained() async {}

    func stopPlayback() { stopPlaybackCount += 1 }

    func setInputMuted(_ muted: Bool) { self.muted.append(muted) }

    func resume() throws {}

    /// A system audio event (interruption, route loss…).
    func emit(_ event: VoiceAudioEvent) {
        for sink in eventSinks { sink.yield(event) }
    }

    func feed(_ frame: VoiceMicFrame) {
        for sink in microphones { sink.yield(frame) }
    }
}

/// An utterance that returns a fixed transcript.
final class FakeUtterance: VoiceUtterance {
    private let text: String
    private let sink: AsyncStream<String>.Continuation
    private let stream: AsyncStream<String>
    private let counts = Mutex((appended: 0, cancelled: false))

    init(text: String) {
        self.text = text
        (stream, sink) = AsyncStream<String>.makeStream()
    }

    var appendedChunks: Int { counts.withLock { $0.appended } }
    var wasCancelled: Bool { counts.withLock { $0.cancelled } }

    func partials() -> AsyncStream<String> { stream }

    func append(_ pcm: Data) async { counts.withLock { $0.appended += 1 } }

    func finish() async throws -> String {
        sink.finish()
        return text
    }

    func cancel() async {
        counts.withLock { $0.cancelled = true }
        sink.finish()
    }
}

/// A recognizer that answers each utterance with the next scripted transcript (`""` once the script is used up).
final class FakeRecognizer: VoiceRecognizing {
    private let state = Mutex((transcripts: [String](), utterances: [FakeUtterance](), prepared: 0))

    init(transcripts: [String] = []) {
        state.withLock { $0.transcripts = transcripts }
    }

    /// The next utterances will answer with `lines`, in order.
    func say(_ lines: String...) { state.withLock { $0.transcripts.append(contentsOf: lines) } }

    var utterances: [FakeUtterance] { state.withLock { $0.utterances } }
    var prepareCount: Int { state.withLock { $0.prepared } }

    func prepare() async { state.withLock { $0.prepared += 1 } }

    func begin(sampleRate: Int) async throws -> any VoiceUtterance {
        state.withLock { state in
            let utterance = FakeUtterance(text: state.transcripts.isEmpty ? "" : state.transcripts.removeFirst())
            state.utterances.append(utterance)
            return utterance
        }
    }
}

/// One spoken reply: the test plays its audio events and reads the text it was given.
final class FakeSpeechSession: VoiceSpeechSession {
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let sink: AsyncStream<VoiceSpeechEvent>.Continuation
    private let log = Mutex((text: [String](), finished: false, stopped: false))

    init() {
        (stream, sink) = AsyncStream<VoiceSpeechEvent>.makeStream()
    }

    var appended: [String] { log.withLock { $0.text } }
    var wasFinished: Bool { log.withLock { $0.finished } }
    var wasStopped: Bool { log.withLock { $0.stopped } }

    func output() -> AsyncStream<VoiceSpeechEvent> { stream }

    func append(_ text: String) async { log.withLock { $0.text.append(text) } }

    func finish() async { log.withLock { $0.finished = true } }

    func stop() async { log.withLock { $0.stopped = true } }

    func emit(_ event: VoiceSpeechEvent) { sink.yield(event) }
}

/// Opens a `FakeSpeechSession` per reply.
final class FakeSpeaker: VoiceSpeaking {
    private let state = Mutex((sessions: [FakeSpeechSession](), prepared: 0))

    var sessions: [FakeSpeechSession] { state.withLock { $0.sessions } }

    func begin() async -> any VoiceSpeechSession {
        state.withLock { state in
            let session = FakeSpeechSession()
            state.sessions.append(session)
            return session
        }
    }

    func prepare() async { state.withLock { $0.prepared += 1 } }
}

/// The WebRTC side of GPT-Live without WebRTC: records what the conversation sends, lets a test deliver server events.
@MainActor
final class FakeLivePeer: LiveVoicePeer {
    var onMessage: (@MainActor (String) -> Void)?
    var onDisconnected: (@MainActor () -> Void)?
    var onAudioPaused: (@MainActor (Bool) -> Void)?
    var onSpeakingChanged: (@MainActor (Bool) -> Void)?
    var onLevels: (@MainActor (Float, Float) -> Void)?
    var offerError: (any Error)?
    private(set) var offers = 0
    private(set) var answers: [String] = []
    private(set) var sent: [String] = []
    private(set) var microphoneStates: [Bool] = []
    private(set) var closeCount = 0

    func makeOffer() async throws -> String {
        offers += 1
        if let offerError { throw offerError }
        return "v=0\r\no=offer\r\n"
    }

    func acceptAnswer(_ sdp: String) async throws { answers.append(sdp) }

    @discardableResult
    func send(_ text: String) -> Bool {
        sent.append(text)
        return true
    }

    func setMicrophoneEnabled(_ enabled: Bool) { microphoneStates.append(enabled) }

    func close() { closeCount += 1 }

    /// The server's `session.closed` event.
    func deliverClosed(reason: String = "closed") {
        onMessage?(#"{"type":"session.closed","reason":"\#(reason)"}"#)
    }
}

/// ActivityKit without ActivityKit.
@MainActor
final class FakeVoiceActivityHost: VoiceActivityHosting {
    var isAllowed = true
    var startError: (any Error)?
    private(set) var started: [(attributes: VoiceActivityAttributes, state: VoiceActivityAttributes.ContentState)] = []
    private(set) var updates: [(id: String, state: VoiceActivityAttributes.ContentState)] = []
    private(set) var ended: [String] = []

    func start(attributes: VoiceActivityAttributes, state: VoiceActivityAttributes.ContentState) throws -> String {
        if let startError { throw startError }
        started.append((attributes, state))
        return "voice-activity-\(started.count)"
    }

    func update(id: String, state: VoiceActivityAttributes.ContentState) async { updates.append((id, state)) }

    func end(id: String) async { ended.append(id) }
}

/// Time that only moves when a test says so: sleepers wake when `advance` reaches their deadline and throw
/// `CancellationError` when their task is cancelled, like `Task.sleep`.
final class VoiceTestClock: Sendable {
    private struct Waiter {
        var deadline: Duration
        var continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var offset = Duration.zero
        var nextID = 0
        var waiters: [Int: Waiter] = [:]
        var cancelled: Set<Int> = []
    }

    private let state = Mutex(State())
    private let origin = ContinuousClock.now

    var now: ContinuousClock.Instant { origin + state.withLock { $0.offset } }
    var voiceSleep: VoiceSleep { { [self] duration in try await sleep(duration) } }
    var voiceClock: VoiceClock { { [self] in now } }
    var waiterCount: Int { state.withLock { $0.waiters.count } }

    func sleep(_ duration: Duration) async throws {
        let id = state.withLock { state in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = state.withLock { state -> (resume: Bool, cancel: Bool) in
                    if state.cancelled.contains(id) { return (false, true) }
                    if duration <= .zero { return (true, false) }
                    state.waiters[id] = Waiter(deadline: state.offset + duration, continuation: continuation)
                    return (false, false)
                }
                if outcome.resume { continuation.resume() }
                if outcome.cancel { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                state.cancelled.insert(id)
                return state.waiters.removeValue(forKey: id)
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(_ duration: Duration) {
        let due = state.withLock { state -> [Waiter] in
            state.offset += duration
            let offset = state.offset
            let due = state.waiters.filter { $0.value.deadline <= offset }
            for key in due.keys { state.waiters[key] = nil }
            return due.values.sorted { $0.deadline < $1.deadline }
        }
        for waiter in due { waiter.continuation.resume() }
    }
}

/// Every playback-only audio the coordinator's Read aloud asked for.
@MainActor
final class ReadAloudAudios {
    private(set) var made: [FakeVoiceAudio] = []

    func make() -> FakeVoiceAudio {
        let audio = FakeVoiceAudio()
        made.append(audio)
        return audio
    }
}

/// A voice coordinator over fakes: audio, recognizer, speaker, peer, activity host, a manual clock and the dashboard's
/// `FakeVoiceService`. Nothing here touches the microphone, Speech, a speaker or the network.
@MainActor
final class VoiceRig {
    let coordinator: VoiceSessionCoordinator
    let service: FakeVoiceService
    let audio = FakeVoiceAudio()
    let recognizer = FakeRecognizer()
    let speaker = FakeSpeaker()
    let readAloudAudios = ReadAloudAudios()
    let peer = FakeLivePeer()
    let activity = FakeVoiceActivityHost()
    let clock = VoiceTestClock()

    init(dashboard: FakeDashboard, preferences: Preferences) {
        service = dashboard.voice
        let speaker = speaker
        let readAloudAudios = readAloudAudios
        coordinator = VoiceSessionCoordinator(
            dashboard: dashboard, preferences: preferences,
            identity: { _, title in
                LiveActivityCoordinator.Identity(title: title ?? "Chat", agentName: "Hermes", avatarFile: nil, profile: nil)
            },
            makeSpeaker: { _, _ in speaker },
            makeReadAloudAudio: { readAloudAudios.make() },
            sleep: clock.voiceSleep,
            now: clock.voiceClock
        )
        coordinator.makeAudio = { [audio] in audio }
        coordinator.makePeer = { [peer] in peer }
        coordinator.makeRecognizer = { [recognizer] _, _ in recognizer }
        coordinator.activityHost = activity
    }

    /// Starts a session for `controller` and returns once the engine is up (GPT-Live) or built (chained).
    func start(_ controller: VoiceChatController) async {
        let coordinator = coordinator
        Task { await coordinator.start(controller) }
        _ = await eventually { coordinator.active === controller && coordinator.session != nil }
    }

    /// Moves the manual clock by `duration` and lets what it wakes run.
    func advance(_ duration: Duration) async {
        await drainMainActor()
        clock.advance(duration)
        await drainMainActor()
    }
}
