import Foundation
import HermesCore
import Observation

/// Live conversation: a full-duplex voice model (GPT-Live, Gemini Live; a `LiveVoiceTransport`) talks to the user and
/// delegates work to Hermes turns. Port of `use-voice-live-conversation.ts`. There is no `transcribing` phase: the
/// voice model owns speech.
@MainActor @Observable
public final class LiveVoiceConversation: VoiceSessionControlling {
    public private(set) var phase: VoicePhase = .idle
    public private(set) var isMuted = false
    /// The user's latest words (the voice model's transcript of the microphone), kept after they stop.
    public private(set) var userText = ""
    /// The user spoke and the voice has not answered yet.
    public private(set) var hasHeardSpeech = false
    public let levels = VoiceLevels()

    @ObservationIgnored weak var host: (any VoiceTurnHosting)?
    @ObservationIgnored let transport: any LiveVoiceTransport
    @ObservationIgnored let options: VoiceOptions
    @ObservationIgnored let tuning: VoiceTuning
    @ObservationIgnored let sleep: VoiceSleep
    @ObservationIgnored let now: VoiceClock

    @ObservationIgnored var transcript: LiveTranscriptBuffer
    @ObservationIgnored var relay: LiveRelayState?
    /// The model's restatement of the request Hermes is answering; the same hand-off again is that request, not a new one.
    @ObservationIgnored var runningRequest: String?
    @ObservationIgnored var isActive = false
    @ObservationIgnored var isConnecting = false
    @ObservationIgnored var isClosing = false
    @ObservationIgnored var isVoiceSpeaking = false
    @ObservationIgnored var isAudioPaused = false
    @ObservationIgnored var userUtterance = ""
    /// The approval the voice was told to ask about (observed: the bar says "Say approve or deny").
    var promptedApprovalID: String?
    @ObservationIgnored var answeredApprovalID: String?
    /// A hand-off waiting for the user's words while an approval is pending (see `holdHandOff`).
    @ObservationIgnored var heldHandOff: LiveHeldHandOff?
    /// The pending approval when the user's current utterance began: only that request may be answered by it.
    @ObservationIgnored var utteranceApprovalID: String?
    @ObservationIgnored var startTask: Task<Void, Never>?
    @ObservationIgnored var relayTask: Task<Void, Never>?
    @ObservationIgnored var judgeTask: Task<Void, Never>?
    @ObservationIgnored var closeTask: Task<Void, Never>?
    @ObservationIgnored var holdTask: Task<Void, Never>?
    @ObservationIgnored var watchTask: Task<Void, Never>?
    @ObservationIgnored private var continuations: [UUID: AsyncStream<VoiceSessionEvent>.Continuation] = [:]

    public init(
        host: any VoiceTurnHosting,
        transport: any LiveVoiceTransport,
        options: VoiceOptions,
        tuning: VoiceTuning = .standard,
        sleep: @escaping VoiceSleep = ContinuousClock.voiceSleep,
        now: @escaping VoiceClock = ContinuousClock.voiceNow
    ) {
        self.host = host
        self.transport = transport
        self.options = options
        self.tuning = tuning
        self.sleep = sleep
        self.now = now
        transcript = LiveTranscriptBuffer(tuning: tuning)
    }

    // MARK: VoiceSessionControlling

    public func events() -> AsyncStream<VoiceSessionEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<VoiceSessionEvent>.makeStream()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    public func start() async {
        guard !isActive, !isClosing else { return }
        isActive = true
        isConnecting = true
        phase = .connecting
        transport.attach(levels: levels)
        transport.onEvent = { [weak self] event in self?.handle(event) }
        let task = Task<Void, Never> { [weak self] in await self?.connect() }
        startTask = task
        await task.value
    }

    public func end() async {
        finish(.user, sendClose: true)
    }

    public func setMuted(_ muted: Bool) {
        guard isActive, muted != isMuted else { return }
        isMuted = muted
        if muted { levels.input = 0 }
        transport.setMuted(muted)
    }

    /// Listening: tell the voice to answer now · thinking/speaking with a running turn: interrupt Hermes.
    public func primaryAction() {
        guard isActive, !isConnecting else { return }
        switch phase {
        case .listening:
            transport.instruct("The user has finished speaking. Respond now to what they said.")
        case .thinking, .speaking:
            guard let host, host.isTurnRunning else { return }
            Task { await host.interrupt() }
        default:
            break
        }
    }

    public func holdBegan() {}

    public func holdEnded() {}

    // MARK: Start

    private func connect() async {
        do {
            try await transport.connect(history: host?.liveSeedHistory() ?? [])
            guard isActive else { return }
            isConnecting = false
            refreshPhase()
            startWatch()
        } catch {
            guard isActive else { return }
            let reason = VoiceEndReason.failed("Couldn't start \(transport.engineName). \(error.localizedDescription)")
            finish(reason, sendClose: false)
        }
    }

    // MARK: Events

    func handle(_ event: LiveTransportEvent) {
        if isClosing {
            switch event {
            case .closed, .disconnected: closeTransport()
            default: break
            }
            return
        }
        guard isActive else { return }
        switch event {
        case .transcript(let fragment):
            transcriptArrived(fragment)
        case .delegation(let id, let action):
            delegate(id: id, action)
        case .notice(let message):
            emit(.notice(message))
        case .speaking(let speaking):
            isVoiceSpeaking = speaking
            if !speaking { levels.output = 0 }
            refreshPhase()
        case .audioPaused(let paused):
            isAudioPaused = paused
            refreshPhase()
        case .closed(let reason, let seconds):
            let message = LiveVoiceProtocol.endedMessage(reason: reason, usageSeconds: seconds)
            finish(.closedByServer(message), sendClose: false)
        case .disconnected:
            let message = LiveVoiceProtocol.endedMessage(reason: "connection_lost", usageSeconds: nil)
            finish(.closedByServer(message), sendClose: false)
        }
    }

    private func transcriptArrived(_ fragment: LiveTranscriptFragment) {
        transcript.append(fragment)
        hasHeardSpeech = fragment.speaker == .user
        if fragment.speaker == .user { userText = transcript.userRun }
        guard fragment.speaker == .user else { return }
        if userUtterance.isEmpty { utteranceApprovalID = pendingApprovalPrompt?.id }
        userUtterance += fragment.text
        // The voice model answers a bare "stop" itself and never delegates it, so the stop phrase is judged on the
        // whole user utterance once it settles ("stop" ends the chat; "stop the container" is a request).
        judgeTask?.cancel()
        let sleep = self.sleep
        let wait = tuning.liveUtteranceJudge
        judgeTask = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            self?.judgeUtterance()
        }
    }

    private func judgeUtterance() {
        let utterance = userUtterance
        userUtterance = ""
        judgeTask = nil
        guard isActive else { return }
        if let outcome = answerApproval(byWords: utterance) {
            dropHeldHandOff()
            transport.approvalClosed(approved: outcome == .approved)
            return
        }
        if VoiceStopPhrase.matches(utterance, phrases: options.stopPhrases) {
            finish(.stopPhrase, sendClose: true)
            return
        }
        // What the user said was not an answer: a hand-off held for it is a request after all.
        releaseHandOff()
    }

    func delegate(id: String, _ action: LiveDelegation, released: Bool = false) {
        let (context, heard) = LiveVoiceProtocol.delegationPrompt(transcript.contextWindow())
        let restated: String?
        switch action {
        case .cancel:
            cancelDelegation()
            return
        case .ask(let request), .steer(let request):
            restated = request.map(LiveVoiceProtocol.collapse).flatMap { $0.isEmpty ? nil : $0 }
        }
        // Gemini can send one hand-off twice, about a second apart: the same request again is the turn already running.
        if case .ask = action, let restated, relay != nil, restated == runningRequest { return }
        // A hand-off with the model's restatement made while an approval waits may be the user's answer, which the
        // transcript has not delivered yet.
        if !released, restated != nil, pendingApprovalPrompt != nil {
            holdHandOff(LiveHeldHandOff(id: id, action: action, restated: restated))
            return
        }
        // The stop phrase is judged on what the user said; a model restatement is never a bare "stop".
        // "approve" said to a pending approval is the answer, not a request for Hermes.
        if restated == nil, !heard.isEmpty, let outcome = answerApproval(byWords: heard) {
            userUtterance = ""
            judgeTask?.cancel()
            judgeTask = nil
            sendSpeech(delegationID: id, outcome.sentence)
            return
        }
        if !heard.isEmpty, restated == nil, VoiceStopPhrase.matches(heard, phrases: options.stopPhrases) {
            finish(.stopPhrase, sendClose: true)
            return
        }
        let prompt = restated ?? heard
        guard let host else { return }
        // A newer request or a change supersedes an in-flight turn: stop it so the answer the voice speaks is for the
        // last ask, and drop the old answer still waiting to be said.
        let supersedes = host.isTurnRunning
        if relay != nil { transport.dropQueuedSpeech() }
        runningRequest = restated
        relay = LiveRelayState(
            delegationID: id,
            baseline: Set(host.replySegments().map(\.id)),
            submittedAt: now()
        )
        startRelay()
        refreshPhase()
        Task { [weak self] in
            if supersedes { await host.interrupt() }
            do {
                try await host.submit(prompt, origin: .voiceLive(context: context))
            } catch {
                self?.delegationFailed(id: id)
            }
        }
    }

    /// "Cancel that": stop Hermes, nothing in its place.
    private func cancelDelegation() {
        transport.dropQueuedSpeech()
        runningRequest = nil
        clearDelegation()
        guard let host, host.isTurnRunning else { return }
        Task { await host.interrupt() }
    }

    private func delegationFailed(id: String) {
        guard isActive else { return }
        sendSpeech(delegationID: id, "Sorry, I could not reach Hermes for that request.")
        if relay?.delegationID == id { clearDelegation() }
    }

    // MARK: Phase

    func refreshPhase() {
        guard isActive, !isConnecting else { return }
        syncApprovalPrompt()
        if isAudioPaused {
            phase = .paused(.interrupted)
        } else if promptedApprovalID != nil {
            // The voice asking (or about to ask) for the answer is not "Speaking": the bar says what to say.
            phase = .waitingForUser
        } else if isVoiceSpeaking {
            phase = .speaking
        } else if let host, host.pendingInput != .none {
            phase = .waitingForUser
        } else if relay != nil {
            phase = .thinking
        } else {
            phase = .listening
        }
    }

    /// The chat is looked at while the session lasts, not only while a delegation is open: an approval can come up after
    /// the delegation was settled, or from a turn the voice did not start.
    private func startWatch() {
        watchTask?.cancel()
        let sleep = self.sleep
        let interval = tuning.liveRelayInterval
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                refreshPhase()
            }
        }
    }

    // MARK: End

    func finish(_ reason: VoiceEndReason, sendClose: Bool) {
        guard isActive else { return }
        isActive = false
        isConnecting = false
        startTask?.cancel()
        startTask = nil
        relayTask?.cancel()
        relayTask = nil
        watchTask?.cancel()
        watchTask = nil
        dropHeldHandOff()
        judgeTask?.cancel()
        judgeTask = nil
        relay = nil
        runningRequest = nil
        userUtterance = ""
        promptedApprovalID = nil
        isVoiceSpeaking = false
        isAudioPaused = false
        isMuted = false
        userText = ""
        hasHeardSpeech = false
        levels.output = 0
        levels.input = 0
        phase = .idle
        let requested = transport.requestClose(send: sendClose)
        emit(.ended(reason))
        guard requested else {
            closeTransport()
            return
        }
        // Wait for `session.closed` so the vendor books the usage; close anyway after the bound.
        isClosing = true
        let sleep = self.sleep
        let wait = tuning.liveCloseWait
        closeTask = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            self?.closeTransport()
        }
    }

    private func closeTransport() {
        closeTask?.cancel()
        closeTask = nil
        isClosing = false
        transport.onEvent = nil
        transport.close()
    }

    func emit(_ event: VoiceSessionEvent) {
        for continuation in continuations.values { continuation.yield(event) }
    }
}
