import Foundation
import HermesCore
import Synchronization

@testable import HermesVoice

// Fakes and a manual clock for the chained conversation tests. Nothing here waits in real time.

struct ConvError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// Time that only moves when a test says so; sleepers wake when their deadline is reached.
final class ConvClock: Sendable {
    private struct Waiter {
        var deadline: Duration
        var continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var offset = Duration.zero
        var waiters: [Waiter] = []
    }

    private let state = Mutex(State())
    private let origin = ContinuousClock.now

    var now: ContinuousClock.Instant { origin + state.withLock { $0.offset } }
    var waiterCount: Int { state.withLock { $0.waiters.count } }
    var voiceSleep: VoiceSleep { { [self] duration in await sleep(duration) } }
    var voiceClock: VoiceClock { { [self] in now } }

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let immediate = state.withLock { state -> Bool in
                if duration <= .zero { return true }
                state.waiters.append(Waiter(deadline: state.offset + duration, continuation: continuation))
                return false
            }
            if immediate { continuation.resume() }
        }
    }

    func advance(_ duration: Duration) {
        let due = state.withLock { state -> [Waiter] in
            state.offset += duration
            let offset = state.offset
            let due = state.waiters.filter { $0.deadline <= offset }
            state.waiters.removeAll { $0.deadline <= offset }
            return due.sorted { $0.deadline < $1.deadline }
        }
        for waiter in due { waiter.continuation.resume() }
    }

    /// Wakes every sleeper so no continuation is left dangling at the end of a test.
    func releaseAll() {
        let all = state.withLock { state -> [Waiter] in
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in all { waiter.continuation.resume() }
    }
}

@MainActor
func eventually(limit: Int = 200_000, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<limit {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

@MainActor
func eventuallyAsync(limit: Int = 200_000, _ condition: () async -> Bool) async -> Bool {
    for _ in 0..<limit {
        if await condition() { return true }
        await Task.yield()
    }
    return await condition()
}

// MARK: Host

@MainActor
final class ConvFakeHost: VoiceTurnHosting {
    var isTurnRunning = false
    var isConnected = true
    var pendingInput = VoicePendingInput.none
    var pendingApproval: VoiceApprovalPrompt?
    /// What `answerApproval` was given; like the chat, answering settles the request at once.
    var approvalAnswers: [(choice: ApprovalChoice, requestID: String)] = []
    var segments: [VoiceReplySegment] = []
    var submits: [(text: String, origin: PromptOrigin)] = []
    var submitError: Error?
    var startsTurnOnSubmit = true
    var interruptCount = 0
    var parked: [String] = []

    func replySegments() -> [VoiceReplySegment] { segments }

    func answerApproval(_ choice: ApprovalChoice, requestID: String) -> Bool {
        guard pendingApproval?.id == requestID else { return false }
        approvalAnswers.append((choice, requestID))
        pendingApproval = nil
        pendingInput = .none
        return true
    }
    func activeToolLabel() -> String? { nil }
    func liveSeedHistory() -> [VoiceLiveHistoryMessage] { [] }

    func submit(_ text: String, origin: PromptOrigin) async throws {
        if let submitError { throw submitError }
        submits.append((text, origin))
        if startsTurnOnSubmit { isTurnRunning = true }
    }

    func interrupt() async {
        interruptCount += 1
        isTurnRunning = false
    }

    func park(_ text: String) {
        parked.append(text)
    }
}

// MARK: Audio

@MainActor
final class ConvFakeAudio: VoiceAudio {
    var startError: Error?
    var startCount = 0
    var stopCount = 0
    var stopPlaybackCount = 0
    var resumeCalls = 0
    var resumeFailures = 0
    var drainedCount = 0
    var played: [(pcm: Data, rate: Double)] = []
    var inputMuted: [Bool] = []
    var isPlaying = false
    private var micSink: AsyncStream<VoiceMicFrame>.Continuation?
    private var eventSink: AsyncStream<VoiceAudioEvent>.Continuation?

    func start(duplex: VoiceDuplex) async throws {
        startCount += 1
        if let startError { throw startError }
    }

    func stop() { stopCount += 1 }

    func microphone() -> AsyncStream<VoiceMicFrame> {
        let (stream, sink) = AsyncStream.makeStream(of: VoiceMicFrame.self)
        micSink = sink
        return stream
    }

    func events() -> AsyncStream<VoiceAudioEvent> {
        let (stream, sink) = AsyncStream.makeStream(of: VoiceAudioEvent.self)
        eventSink = sink
        return stream
    }

    func play(_ pcm: Data, sampleRate: Double) { played.append((pcm, sampleRate)) }
    func drained() async { drainedCount += 1 }
    func stopPlayback() { stopPlaybackCount += 1 }
    func setInputMuted(_ muted: Bool) { inputMuted.append(muted) }

    func resume() throws {
        resumeCalls += 1
        if resumeFailures > 0 {
            resumeFailures -= 1
            throw ConvError(text: "resume failed")
        }
    }

    func emit(_ event: VoiceAudioEvent) { eventSink?.yield(event) }

    func earconCount(_ earcon: VoiceEarcon) -> Int {
        let data = VoiceTones.earcon(earcon)
        return played.filter { $0.pcm == data }.count
    }
}

// MARK: Recognition

final class ConvFakeUtterance: VoiceUtterance, Sendable {
    private struct State {
        var appended: [Data] = []
        var cancelled = false
        var finishCalls = 0
        var result: Result<String, any Error> = .success("")
    }

    private let state = Mutex(State())
    private let stream: AsyncStream<String>
    private let sink: AsyncStream<String>.Continuation

    init() {
        (stream, sink) = AsyncStream.makeStream(of: String.self)
    }

    var appended: [Data] { state.withLock { $0.appended } }
    var cancelled: Bool { state.withLock { $0.cancelled } }
    var finishCalls: Int { state.withLock { $0.finishCalls } }

    func setResult(_ result: Result<String, any Error>) { state.withLock { $0.result = result } }
    func emitPartial(_ text: String) { sink.yield(text) }

    func partials() -> AsyncStream<String> { stream }
    func append(_ pcm: Data) async { state.withLock { $0.appended.append(pcm) } }

    func finish() async throws -> String {
        let result = state.withLock { state -> Result<String, any Error> in
            state.finishCalls += 1
            return state.result
        }
        return try result.get()
    }

    func cancel() async { state.withLock { $0.cancelled = true } }
}

final class ConvFakeRecognizer: VoiceRecognizing, Sendable {
    private struct State {
        var utterances: [ConvFakeUtterance] = []
        var rates: [Int] = []
        var prepareCount = 0
        var beginError: (any Error)?
    }

    private let state = Mutex(State())

    var utterances: [ConvFakeUtterance] { state.withLock { $0.utterances } }
    var rates: [Int] { state.withLock { $0.rates } }
    var prepareCount: Int { state.withLock { $0.prepareCount } }
    func setBeginError(_ error: (any Error)?) { state.withLock { $0.beginError = error } }

    func prepare() async { state.withLock { $0.prepareCount += 1 } }

    func begin(sampleRate: Int) async throws -> any VoiceUtterance {
        let utterance = ConvFakeUtterance()
        let failure = state.withLock { state -> (any Error)? in
            if let error = state.beginError { return error }
            state.utterances.append(utterance)
            state.rates.append(sampleRate)
            return nil
        }
        if let failure { throw failure }
        return utterance
    }
}

// MARK: Speech

final class ConvFakeSpeechSession: VoiceSpeechSession, Sendable {
    private struct State {
        var appended: [String] = []
        var finishCount = 0
        var stopCount = 0
    }

    private let state = Mutex(State())
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let sink: AsyncStream<VoiceSpeechEvent>.Continuation
    private let autoFinish: Bool

    init(autoFinish: Bool) {
        self.autoFinish = autoFinish
        (stream, sink) = AsyncStream.makeStream(of: VoiceSpeechEvent.self)
    }

    var appended: [String] { state.withLock { $0.appended } }
    var finishCount: Int { state.withLock { $0.finishCount } }
    var stopCount: Int { state.withLock { $0.stopCount } }

    func emit(_ event: VoiceSpeechEvent) { sink.yield(event) }

    func output() -> AsyncStream<VoiceSpeechEvent> { stream }
    func append(_ text: String) async { state.withLock { $0.appended.append(text) } }

    func finish() async {
        state.withLock { $0.finishCount += 1 }
        if autoFinish { sink.yield(.finished) }
    }

    func stop() async { state.withLock { $0.stopCount += 1 } }
}

final class ConvFakeSpeaker: VoiceSpeaking, Sendable {
    private struct State {
        var sessions: [ConvFakeSpeechSession] = []
        var prepareCount = 0
        var autoFinish = false
    }

    private let state = Mutex(State())

    var sessions: [ConvFakeSpeechSession] { state.withLock { $0.sessions } }
    var prepareCount: Int { state.withLock { $0.prepareCount } }
    func setAutoFinish(_ value: Bool) { state.withLock { $0.autoFinish = value } }

    func prepare() async { state.withLock { $0.prepareCount += 1 } }

    func begin() async -> any VoiceSpeechSession {
        state.withLock { state -> ConvFakeSpeechSession in
            let session = ConvFakeSpeechSession(autoFinish: state.autoFinish)
            state.sessions.append(session)
            return session
        }
    }
}

// MARK: Rig

/// Collects what the conversation emits.
@MainActor
final class ConvEventLog {
    private(set) var notices: [String] = []
    private(set) var ended: VoiceEndReason?
    private(set) var finished = false

    init(_ conversation: VoiceConversation) {
        let stream = conversation.events()
        Task { [weak self] in
            for await event in stream {
                switch event {
                case .notice(let text): self?.notices.append(text)
                case .ended(let reason): self?.ended = reason
                }
            }
            self?.finished = true
        }
    }
}

/// A conversation wired to fakes and the manual clock.
@MainActor
final class ConvRig {
    let host = ConvFakeHost()
    let audio = ConvFakeAudio()
    let recognizer = ConvFakeRecognizer()
    let speaker = ConvFakeSpeaker()
    let clock = ConvClock()
    let conversation: VoiceConversation
    let log: ConvEventLog

    init(options: VoiceOptions = ConvRig.options()) {
        conversation = VoiceConversation(
            host: host,
            audio: audio,
            recognizer: recognizer,
            speaker: speaker,
            options: options,
            sleep: clock.voiceSleep,
            now: clock.voiceClock
        )
        log = ConvEventLog(conversation)
    }

    static func options(
        inputMode: VoiceOptions.InputMode = .handsFree,
        bargeIn: Bool = true,
        sounds: Bool = true
    ) -> VoiceOptions {
        VoiceOptions(inputMode: inputMode, bargeIn: bargeIn, sounds: sounds)
    }

    var phase: VoicePhase { conversation.phase }

    /// Lets queued main-actor work run.
    func settle() async {
        for _ in 0..<200 { await Task.yield() }
    }

    func waitFor(_ phase: VoicePhase) async -> Bool {
        await eventually { self.conversation.phase == phase }
    }

    /// Starts and waits until an utterance is open.
    func startListening() async {
        await conversation.start()
        _ = await waitForUtterance(count: 1)
    }

    func waitForUtterance(count: Int) async -> Bool {
        await eventually { self.recognizer.utterances.count >= count && self.conversation.utterance != nil }
    }

    /// Ends the open utterance with `text` as its transcript.
    func utter(_ text: String) async {
        _ = await eventually { self.conversation.utterance != nil }
        recognizer.utterances.last?.setResult(.success(text))
        conversation.handle(.level(0.9))
        conversation.handle(.utteranceEnded(forced: false))
    }

    /// Speaks `text` and waits for the turn to be submitted and the reply session to open.
    func submitTurn(_ text: String = "hello there") async {
        await utter(text)
        _ = await eventually { self.conversation.phase == .thinking }
    }

    /// One reply poll: time moves by `replyPoll`, then everything it triggers settles.
    func tick(_ times: Int = 1) async {
        for _ in 0..<times {
            await settle()
            clock.advance(.milliseconds(150))
            await settle()
        }
    }

    var session: ConvFakeSpeechSession? { speaker.sessions.last }

    func teardown() async {
        await conversation.end()
        clock.releaseAll()
    }
}

enum ConvPCM {
    /// 16 kHz s16le frame: a loud square wave (level ≈ 0.9) or silence.
    static func frame(loud: Bool, samples: Int = 1600) -> VoiceMicFrame {
        var data = Data(capacity: samples * 2)
        for index in 0..<samples {
            let value: Int16 = loud ? (index.isMultiple(of: 2) ? 9830 : -9830) : 0
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return VoiceMicFrame(pcm: data, sampleRate: 16000)
    }
}

/// Collects pipeline reports.
final class ConvReportLog: Sendable {
    private let state = Mutex<[VoicePipelineReport]>([])

    init(_ reports: AsyncStream<VoicePipelineReport>) {
        Task {
            for await report in reports { self.state.withLock { $0.append(report) } }
        }
    }

    var all: [VoicePipelineReport] { state.withLock { $0 } }
}
