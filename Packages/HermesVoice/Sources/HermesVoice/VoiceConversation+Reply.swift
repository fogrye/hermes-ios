import Foundation
import HermesCore

// The reply: feeding the speaker while the turn streams, playing what it returns, interrupting it.
extension VoiceConversation {
    static let speakFailedNotice = "Couldn't speak this reply."

    // MARK: Opening

    /// The turn was submitted: open a speech session and wait for the reply.
    func startReply() async {
        replyEpoch += 1
        let epoch = replyEpoch
        stopSession()
        fedLengths = [:]
        lastFedSegment = nil
        spokenText = ""
        finishSent = false
        awaitingReply = true
        caption = ""
        let opened = await speaker.begin()
        guard replyEpoch == epoch, !isEnding, phase != .idle else {
            await opened.stop()
            return
        }
        session = opened
        let output = opened.output()
        speechTask = Task { [weak self] in
            for await event in output {
                guard let self else { return }
                await self.handle(event, epoch: epoch)
            }
        }
        if isPaused {
            pausedFrom = .thinking
        } else if phase == .transcribing {
            phase = .thinking
            if options.sounds { thinking.start() }
            applyMonitor()
        }
    }

    /// Drops the current speech session (and its playback) without touching the conversation phase.
    private func stopSession() {
        speechTask?.cancel()
        speechTask = nil
        guard let closing = session else { return }
        session = nil
        audio.stopPlayback()
        Task { await closing.stop() }
    }

    // MARK: Speech events

    private func handle(_ event: VoiceSpeechEvent, epoch: Int) async {
        guard epoch == replyEpoch, !isEnding else { return }
        switch event {
        case .audio(let pcm, let sampleRate):
            guard !isPaused else { return }
            thinking.stop()
            audio.play(pcm, sampleRate: sampleRate)
            pipeline.send(.playing(true))
            if phase == .thinking { phase = .speaking }
        case .finished:
            await replyFinished(epoch: epoch)
        case .failed:
            replyFailed(epoch: epoch)
        }
    }

    private func replyFinished(epoch: Int) async {
        await audio.drained()
        guard epoch == replyEpoch, !isEnding else { return }
        session = nil
        speechTask = nil
        awaitingReply = false
        pipeline.send(.playing(false))
        switch phase {
        case .thinking, .speaking, .waitingForUser: settleAfterReply()
        default: break
        }
    }

    private func replyFailed(epoch: Int) {
        guard epoch == replyEpoch else { return }
        session = nil
        speechTask = nil
        thinking.stop()
        pipeline.send(.playing(false))
        guard !isPaused else { return }
        playEarcon(.error)
        post(notice: Self.speakFailedNotice)
        if host?.isTurnRunning != true, phase == .thinking || phase == .speaking || phase == .waitingForUser {
            enterListening()
        }
    }

    /// The reply has been spoken: back to the user.
    private func settleAfterReply() {
        thinking.stop()
        if host?.pendingInput == .approval {
            playEarcon(.attention)
            enterWaiting()
        } else {
            playEarcon(.listening)
            enterListening()
        }
    }

    // MARK: Waiting for the user

    func enterWaiting() {
        thinking.stop()
        phase = .waitingForUser
        caption = ""
        heardSpeech = false
        lastActivity = now()
        applyWaitingInput()
    }

    private func exitWaiting() {
        discardUtterance()
        caption = ""
        if session != nil || host?.isTurnRunning == true {
            awaitingReply = true
            resumeReplyPhase()
        } else {
            enterListening()
        }
    }

    /// Back to waiting for the reply (thinking, or speaking while audio is still playing).
    func resumeReplyPhase() {
        if host?.pendingInput != VoicePendingInput.none {
            enterWaiting()
            return
        }
        phase = audio.isPlaying ? .speaking : .thinking
        if phase == .thinking, options.sounds { thinking.start() }
        applyMonitor()
    }

    // MARK: Interrupting

    func handleBarge(duringPlayback: Bool) {
        guard options.bargeIn, options.inputMode == .handsFree, !isMuted, phase == .thinking || phase == .speaking else { return }
        interruptReply(byVoice: true, duringPlayback: duringPlayback)
    }

    /// The user cut the reply short (by speaking over it or with the button).
    func interruptReply(byVoice: Bool, duringPlayback: Bool = true) {
        let spoken = duringPlayback ? spokenText : ""
        thinking.stop()
        replyEpoch += 1
        awaitingReply = false
        stopSession()
        pipeline.send(.playing(false))
        if host?.isTurnRunning == true {
            Task { [weak self] in await self?.host?.interrupt() }
        }
        bargedLastReply = true
        guard byVoice else {
            enterListening()
            return
        }
        phase = .listening
        caption = ""
        heardSpeech = true
        lastActivity = now()
        echoSpoken = spoken
        discardUtterance()
        openUtterance(mode: .capturingBarge, preroll: true)
    }

    // MARK: Tick

    /// Runs every `tuning.replyPoll`: reply feed, pending input, connection and idle checks.
    func tick() async {
        guard !isEnding else { return }
        guard let host else {
            endSoon(.user)
            return
        }
        checkConnection(host)
        if let feeding = session { await feed(feeding, host: host) }
        reconcile(host)
        if phase == .listening, !host.isTurnRunning, now() - lastActivity >= tuning.idleEnd {
            endSoon(.idle)
        }
    }

    private func reconcile(_ host: any VoiceTurnHosting) {
        switch phase {
        case .thinking:
            if host.pendingInput != VoicePendingInput.none {
                playEarcon(.attention)
                enterWaiting()
            } else if awaitingReply, session == nil, !host.isTurnRunning {
                enterListening()
            }
        case .speaking:
            if awaitingReply, session == nil, !host.isTurnRunning { enterListening() }
        case .waitingForUser:
            if host.pendingInput == VoicePendingInput.none { exitWaiting() }
        default:
            break
        }
    }

    /// Sends the reply text the speaker has not seen yet; closes the speaker once the turn has ended.
    private func feed(_ feeding: any VoiceSpeechSession, host: any VoiceTurnHosting) async {
        // Read the turn state before the text: whatever the text snapshot lacks, the turn had not produced yet.
        let running = host.isTurnRunning
        for piece in newReplyText(host.replySegments()) {
            await feeding.append(piece)
        }
        guard !running, !finishSent, session != nil else { return }
        finishSent = true
        await feeding.finish()
    }

    /// The unsent UTF-16 suffix of every segment in order; `"\n\n"` once between segments.
    private func newReplyText(_ segments: [VoiceReplySegment]) -> [String] {
        var pieces: [String] = []
        for segment in segments {
            let sent = fedLengths[segment.id] ?? 0
            let units = segment.text.utf16
            guard units.count > sent else { continue }
            let start = units.index(units.startIndex, offsetBy: sent)
            var piece = String(segment.text[start...])
            if fedLengths[segment.id] == nil, let last = lastFedSegment, last != segment.id { piece = "\n\n" + piece }
            fedLengths[segment.id] = units.count
            lastFedSegment = segment.id
            spokenText += piece
            pieces.append(piece)
        }
        return pieces
    }
}
