import Foundation
import HermesCore
import Observation

/// GPT-Live conversation engine: the full-duplex voice model talks to the user and delegates work to Hermes turns.
/// Port of `use-voice-live-conversation.ts`. There is no `transcribing` phase: the voice model owns speech.
@MainActor @Observable
public final class LiveVoiceConversation: VoiceSessionControlling {
    public private(set) var phase: VoicePhase = .idle
    public private(set) var isMuted = false
    public private(set) var caption = ""
    public let levels = VoiceLevels()

    @ObservationIgnored weak var host: (any VoiceTurnHosting)?
    @ObservationIgnored let peer: any LiveVoicePeer
    @ObservationIgnored let service: any VoiceServicing
    @ObservationIgnored let options: VoiceOptions
    @ObservationIgnored let tuning: VoiceTuning
    @ObservationIgnored let sleep: VoiceSleep
    @ObservationIgnored let now: VoiceClock

    @ObservationIgnored var transcript: LiveTranscriptBuffer
    @ObservationIgnored var encoder: LiveEventEncoder
    @ObservationIgnored var relay: LiveRelayState?
    @ObservationIgnored var isActive = false
    @ObservationIgnored var isConnecting = false
    @ObservationIgnored var isClosing = false
    @ObservationIgnored var isVoiceSpeaking = false
    @ObservationIgnored var isAudioPaused = false
    @ObservationIgnored var userUtterance = ""
    @ObservationIgnored var startTask: Task<Void, Never>?
    @ObservationIgnored var relayTask: Task<Void, Never>?
    @ObservationIgnored var judgeTask: Task<Void, Never>?
    @ObservationIgnored var closeTask: Task<Void, Never>?
    @ObservationIgnored private var continuations: [UUID: AsyncStream<VoiceSessionEvent>.Continuation] = [:]

    public init(
        host: any VoiceTurnHosting,
        peer: any LiveVoicePeer,
        service: any VoiceServicing,
        options: VoiceOptions,
        tuning: VoiceTuning = .standard,
        sleep: @escaping VoiceSleep = ContinuousClock.voiceSleep,
        now: @escaping VoiceClock = ContinuousClock.voiceNow
    ) {
        self.host = host
        self.peer = peer
        self.service = service
        self.options = options
        self.tuning = tuning
        self.sleep = sleep
        self.now = now
        transcript = LiveTranscriptBuffer(tuning: tuning)
        encoder = LiveEventEncoder(limit: tuning.liveCommentaryLimit)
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
        installPeerCallbacks()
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
        peer.setMicrophoneEnabled(!muted)
        peer.send(encoder.mute(muted))
    }

    /// Listening: tell the voice to answer now · thinking/speaking with a running turn: interrupt Hermes.
    public func primaryAction() {
        guard isActive, !isConnecting else { return }
        switch phase {
        case .listening:
            if let event = encoder.instruct("The user has finished speaking. Respond now to what they said.") {
                peer.send(event)
            }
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

    private func installPeerCallbacks() {
        peer.onMessage = { [weak self] raw in self?.handle(raw) }
        peer.onDisconnected = { [weak self] in self?.peerDisconnected() }
        peer.onAudioPaused = { [weak self] paused in
            self?.isAudioPaused = paused
            self?.refreshPhase()
        }
        peer.onSpeakingChanged = { [weak self] speaking in
            guard let self else { return }
            isVoiceSpeaking = speaking
            levels.output = speaking ? 0.6 : 0
            refreshPhase()
        }
    }

    private func connect() async {
        do {
            let offer = try await peer.makeOffer()
            guard isActive else { return }
            let answer = try await service.createVoiceLiveSession(
                sdpOffer: offer,
                history: host?.liveSeedHistory() ?? [],
                profile: options.profile
            )
            guard isActive else { return }
            try await peer.acceptAnswer(answer.sdp)
            guard isActive else { return }
            isConnecting = false
            refreshPhase()
        } catch {
            guard isActive else { return }
            let reason = VoiceEndReason.failed("Couldn't start GPT-Live. \(error.localizedDescription)")
            finish(reason, sendClose: false)
        }
    }

    // MARK: Events

    func handle(_ raw: String) {
        guard let event = LiveVoiceProtocol.decode(raw) else { return }
        if isClosing {
            if case .sessionClosed = event { closePeer() }
            return
        }
        guard isActive else { return }
        switch event {
        case .sessionStarted:
            break
        case .transcript(let fragment):
            transcriptArrived(fragment)
        case .delegationCreated(let id):
            delegate(id: id)
        case .error(let message):
            emit(.notice(message))
        case .sessionClosed(let reason, let seconds):
            let message = LiveVoiceProtocol.endedMessage(reason: reason, usageSeconds: seconds)
            finish(.closedByServer(message), sendClose: false)
        }
    }

    private func peerDisconnected() {
        if isClosing {
            closePeer()
        } else if isActive {
            let message = LiveVoiceProtocol.endedMessage(reason: "connection_lost", usageSeconds: nil)
            finish(.closedByServer(message), sendClose: false)
        }
    }

    private func transcriptArrived(_ fragment: LiveTranscriptFragment) {
        transcript.append(fragment)
        caption = transcript.caption
        guard fragment.speaker == .user else { return }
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
        guard isActive, VoiceStopPhrase.matches(utterance, phrases: options.stopPhrases) else { return }
        finish(.stopPhrase, sendClose: true)
    }

    private func delegate(id: String) {
        let (context, prompt) = LiveVoiceProtocol.delegationPrompt(transcript.contextWindow())
        if !prompt.isEmpty, VoiceStopPhrase.matches(prompt, phrases: options.stopPhrases) {
            finish(.stopPhrase, sendClose: true)
            return
        }
        guard let host else { return }
        // A newer request supersedes an in-flight turn: stop it so the answer the voice speaks is for the last ask.
        let supersedes = host.isTurnRunning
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

    private func delegationFailed(id: String) {
        guard isActive else { return }
        sendSpeech(delegationID: id, "Sorry, I could not reach Hermes for that request.")
        if relay?.delegationID == id { clearDelegation() }
    }

    // MARK: Phase

    func refreshPhase() {
        guard isActive, !isConnecting else { return }
        if isAudioPaused {
            phase = .paused(.interrupted)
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

    // MARK: End

    func finish(_ reason: VoiceEndReason, sendClose: Bool) {
        guard isActive else { return }
        isActive = false
        isConnecting = false
        startTask?.cancel()
        startTask = nil
        relayTask?.cancel()
        relayTask = nil
        judgeTask?.cancel()
        judgeTask = nil
        relay = nil
        userUtterance = ""
        isVoiceSpeaking = false
        isAudioPaused = false
        isMuted = false
        caption = ""
        levels.output = 0
        levels.input = 0
        phase = .idle
        let requested = sendClose && peer.send(LiveEventEncoder.closeEvent)
        peer.setMicrophoneEnabled(false)
        emit(.ended(reason))
        guard requested else {
            closePeer()
            return
        }
        // Wait for `session.closed` so the vendor books the usage; close anyway after the bound.
        isClosing = true
        let sleep = self.sleep
        let wait = tuning.liveCloseWait
        closeTask = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            self?.closePeer()
        }
    }

    private func closePeer() {
        closeTask?.cancel()
        closeTask = nil
        isClosing = false
        peer.onMessage = nil
        peer.onDisconnected = nil
        peer.onAudioPaused = nil
        peer.onSpeakingChanged = nil
        peer.close()
    }

    func emit(_ event: VoiceSessionEvent) {
        for continuation in continuations.values { continuation.yield(event) }
    }
}
