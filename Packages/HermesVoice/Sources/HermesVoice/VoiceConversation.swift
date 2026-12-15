import Foundation
import HermesCore
import Observation

/// The chained voice conversation: microphone → speech recognition → a normal agent turn → streamed speech, in a loop
/// until `end()`, a spoken stop phrase or a long silence. Port of Hermes Desktop's `use-voice-conversation`.
///
/// Audio frames never touch the main actor: `VoiceInputPipeline` consumes them and reports only what the loop needs.
@MainActor @Observable
public final class VoiceConversation: VoiceSessionControlling {
    public internal(set) var phase: VoicePhase = .idle
    public internal(set) var isMuted = false
    public internal(set) var userText = ""
    /// Speech heard in the open utterance (observed: it enables "Send now").
    var heardSpeech = false
    public var hasHeardSpeech: Bool { heardSpeech }
    public let levels = VoiceLevels()

    // The chat; held weakly so a conversation never keeps its chat alive.
    @ObservationIgnored weak var host: (any VoiceTurnHosting)?
    let audio: any VoiceAudio
    let recognizer: any VoiceRecognizing
    let speaker: any VoiceSpeaking
    let options: VoiceOptions
    let tuning: VoiceTuning
    let sleep: VoiceSleep
    let now: VoiceClock
    let pipeline: VoiceInputPipeline
    let thinking: ThinkingSound

    // Input.
    @ObservationIgnored var utterance: (any VoiceUtterance)?
    @ObservationIgnored var utteranceEpoch = 0
    /// `userText` as it was before the open utterance's first words replaced it: back when that utterance is dropped.
    @ObservationIgnored var textBeforeUtterance: String?
    @ObservationIgnored var holding = false
    @ObservationIgnored var echoSpoken = ""
    @ObservationIgnored var lastActivity: ContinuousClock.Instant

    // Reply.
    @ObservationIgnored var session: (any VoiceSpeechSession)?
    @ObservationIgnored var replyEpoch = 0
    @ObservationIgnored var awaitingReply = false
    @ObservationIgnored var finishSent = false
    @ObservationIgnored var bargedLastReply = false
    @ObservationIgnored var spokenText = ""
    @ObservationIgnored var fedLengths: [String: Int] = [:]
    @ObservationIgnored var lastFedSegment: String?
    /// What the pipeline was last told about playback (it only needs the changes, not one command per audio chunk).
    @ObservationIgnored var pipelinePlaying = false
    @ObservationIgnored var earcons: [VoiceEarcon: Data] = [:]

    // Lifecycle.
    @ObservationIgnored var pausedFrom = VoicePhase.listening
    @ObservationIgnored var isEnding = false
    @ObservationIgnored var hasEnded = false
    @ObservationIgnored var subscribers: [AsyncStream<VoiceSessionEvent>.Continuation] = []
    @ObservationIgnored var openTask: Task<Void, Never>?
    @ObservationIgnored var transcribeTask: Task<Void, Never>?
    @ObservationIgnored var tickTask: Task<Void, Never>?
    @ObservationIgnored var reportsTask: Task<Void, Never>?
    @ObservationIgnored var audioEventsTask: Task<Void, Never>?
    @ObservationIgnored var speechTask: Task<Void, Never>?
    @ObservationIgnored var resumeTask: Task<Void, Never>?

    // Approval by voice (`VoiceConversation+Approval`).
    var approval: ApprovalVoice?
    @ObservationIgnored var answeredApprovalID: String?
    @ObservationIgnored var approvalEpoch = 0
    @ObservationIgnored var approvalTask: Task<Void, Never>?
    @ObservationIgnored var approvalSession: (any VoiceSpeechSession)?
    /// The pending approval when the open utterance was requested: only that request may be answered by it.
    @ObservationIgnored var utteranceApprovalID: String?

    public init(
        host: any VoiceTurnHosting,
        audio: any VoiceAudio,
        recognizer: any VoiceRecognizing,
        speaker: any VoiceSpeaking,
        options: VoiceOptions,
        tuning: VoiceTuning = .standard,
        sleep: @escaping VoiceSleep = ContinuousClock.voiceSleep,
        now: @escaping VoiceClock = ContinuousClock.voiceNow
    ) {
        self.host = host
        self.audio = audio
        self.recognizer = recognizer
        self.speaker = speaker
        self.options = options
        self.tuning = tuning
        self.sleep = sleep
        self.now = now
        pipeline = VoiceInputPipeline(silenceHold: options.silenceHold, tuning: tuning, now: now)
        thinking = ThinkingSound(audio: audio, tuning: tuning, sleep: sleep)
        lastActivity = now()
    }

    // MARK: Events

    public func events() -> AsyncStream<VoiceSessionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: VoiceSessionEvent.self)
        if hasEnded {
            continuation.finish()
        } else {
            subscribers.append(continuation)
        }
        return stream
    }

    /// Shows a notice to the user (the app uses it for fallback notices).
    public func post(notice: String) {
        guard !hasEnded else { return }
        emit(.notice(notice))
    }

    func emit(_ event: VoiceSessionEvent) {
        for subscriber in subscribers { subscriber.yield(event) }
    }

    // MARK: Start and end

    public func start() async {
        guard phase == .idle, !hasEnded, !isEnding else { return }
        phase = .connecting
        async let recognizerReady: Void = recognizer.prepare()
        async let speakerReady: Void = speaker.prepare()
        do {
            try await audio.start(duplex: .full)
        } catch {
            await end(.failed(Self.message(for: error)))
            return
        }
        await recognizerReady
        await speakerReady
        guard phase == .connecting, !isEnding else {
            audio.stop()
            return
        }
        let frames = audio.microphone()
        await pipeline.start(frames: frames)
        startTasks()
        playEarcon(.listening)
        enterListening()
    }

    public func end() async {
        await end(.user)
    }

    func end(_ reason: VoiceEndReason) async {
        guard phase != .idle, !isEnding else { return }
        isEnding = true
        for task in [openTask, transcribeTask, tickTask, reportsTask, audioEventsTask, speechTask, resumeTask, approvalTask] {
            task?.cancel()
        }
        cancelApprovalSpeech()
        thinking.stop()
        discardUtterance()
        let closing = session
        session = nil
        audio.stopPlayback()
        await closing?.stop()
        if options.sounds, Self.playsEndedTone(reason) {
            playEarcon(.ended)
            await audio.drained()
        }
        audio.stop()
        await pipeline.stop()
        phase = .idle
        userText = ""
        textBeforeUtterance = nil
        levels.input = 0
        hasEnded = true
        emit(.ended(reason))
        for subscriber in subscribers { subscriber.finish() }
        subscribers = []
    }

    /// Ends from inside a task the end itself would cancel.
    func endSoon(_ reason: VoiceEndReason) {
        Task { [weak self] in await self?.end(reason) }
    }

    private static func playsEndedTone(_ reason: VoiceEndReason) -> Bool {
        switch reason {
        case .user, .stopPhrase, .idle: true
        case .failed, .closedByServer: false
        }
    }

    static func message(for error: Error) -> String {
        guard let dictation = error as? DictationError else { return error.localizedDescription }
        switch dictation {
        case .microphonePermissionDenied: return "Microphone access is off. Turn it on in Settings."
        case .noMicrophone: return "No microphone is available."
        case .noSpeechDetected: return "No speech was detected."
        case .transcriptionUnavailable(let text), .failed(let text): return text
        }
    }

    private func startTasks() {
        let reports = pipeline.reports
        reportsTask = Task { [weak self] in
            for await report in reports {
                guard let self else { return }
                self.handle(report)
            }
        }
        let events = audio.events()
        audioEventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
        let sleep = sleep
        let interval = tuning.replyPoll
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self else { return }
                await self.tick()
            }
        }
    }

    // MARK: Controls

    public func setMuted(_ muted: Bool) {
        guard muted != isMuted else { return }
        isMuted = muted
        audio.setInputMuted(muted)
        if muted {
            holding = false
            heardSpeech = false
            discardUtterance()
            return
        }
        switch phase {
        case .listening: applyListeningInput()
        case .thinking, .speaking: applyMonitor()
        case .waitingForUser: applyWaitingInput()
        default: break
        }
    }

    public func primaryAction() {
        switch phase {
        case .listening, .waitingForUser:
            if utterance != nil, heardSpeech {
                finishUtterance()
            } else if phase == .listening, utterance == nil, !isMuted, !holding, openTask == nil {
                applyListeningInput()
            } else if phase == .waitingForUser {
                interruptReply(byVoice: false)
            }
        case .thinking, .speaking:
            interruptReply(byVoice: false)
        case .paused(let reason):
            switch reason {
            case .interrupted: startResume()
            case .audioFailed: retryAudio()
            case .offline: break
            }
        case .idle, .connecting, .transcribing:
            break
        }
    }

    public func holdBegan() {
        guard options.inputMode == .holdToTalk, !isMuted, !holding else { return }
        switch phase {
        case .thinking, .speaking: interruptReply(byVoice: false)
        case .waitingForUser: if approval == nil { interruptReply(byVoice: false) }
        case .listening: break
        default: return
        }
        holding = true
        heardSpeech = false
        openUtterance(mode: .hold, preroll: false)
    }

    public func holdEnded() {
        guard holding else { return }
        holding = false
        if utterance != nil {
            finishUtterance()
        } else {
            discardUtterance()
        }
    }

    // MARK: Helpers

    var isPaused: Bool {
        if case .paused = phase { return true }
        return false
    }

    func playEarcon(_ earcon: VoiceEarcon) {
        guard options.sounds else { return }
        let tone = earcons[earcon] ?? VoiceTones.earcon(earcon, tuning: tuning)
        earcons[earcon] = tone
        audio.play(tone, sampleRate: Double(tuning.tonesSampleRate))
    }

    /// Tells the input pipeline whether the reply is audible; only changes are sent (audio arrives in many small chunks).
    func setPipelinePlaying(_ playing: Bool) {
        guard playing != pipelinePlaying else { return }
        pipelinePlaying = playing
        pipeline.send(.playing(playing))
    }
}
