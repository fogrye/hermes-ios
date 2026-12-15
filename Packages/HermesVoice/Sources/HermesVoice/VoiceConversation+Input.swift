import Foundation
import HermesCore

// Listening, utterances and what happens to a transcript.
extension VoiceConversation {
    static let recognitionUnavailableMessage = "Speech recognition isn't available. Check Dictation in Settings."
    static let misheardNotice = "Couldn't understand that. Try again."
    static let busyNotice = "Hermes is still working. Your words are in the message field."

    // MARK: Listening

    func enterListening() {
        thinking.stop()
        awaitingReply = false
        phase = .listening
        heardSpeech = false
        lastActivity = now()
        setPipelinePlaying(false)
        applyListeningInput()
    }

    /// (Re)opens an utterance for the current listening phase, unless muted or in hold-to-talk.
    func applyListeningInput() {
        discardUtterance()
        guard !isMuted, options.inputMode == .handsFree else { return }
        openUtterance(mode: .capture, preroll: false)
    }

    /// Waiting on the user: a single question is answered by voice, and so is an approval once its prompt has been said.
    func applyWaitingInput() {
        discardUtterance()
        guard !isMuted, let host else { return }
        switch host.pendingInput {
        case .question:
            heardSpeech = false
            openUtterance(mode: .capture, preroll: false)
        case .approval:
            guard let approval, !approval.speaking, options.inputMode == .handsFree else { return }
            heardSpeech = false
            openUtterance(mode: .capture, preroll: false)
        case .none:
            return
        }
    }

    /// While a reply is awaited the pipeline only watches for the user talking over it.
    func applyMonitor() {
        discardUtterance()
        let canBarge = options.bargeIn && options.inputMode == .handsFree && !isMuted
        if canBarge {
            pipeline.send(.mode(.monitor, utterance: nil, preroll: false))
        }
    }

    func openUtterance(mode: VoicePipelineMode, preroll: Bool) {
        utteranceApprovalID = phase == .waitingForUser ? approval?.id : nil
        utteranceEpoch += 1
        let epoch = utteranceEpoch
        openTask?.cancel()
        openTask = Task { [weak self] in
            guard let self else { return }
            do {
                let opened = try await recognizer.begin(sampleRate: tuning.micSampleRate)
                guard utteranceEpoch == epoch, !isEnding else {
                    await opened.cancel()
                    return
                }
                utterance = opened
                openTask = nil
                pipeline.send(.mode(mode, utterance: opened, preroll: preroll))
            } catch {
                guard utteranceEpoch == epoch, !isEnding else { return }
                openTask = nil
                recognitionFailed(error)
            }
        }
    }

    /// Cancels the open (or opening) utterance and stops the pipeline feeding it.
    func discardUtterance() {
        utteranceEpoch += 1
        openTask?.cancel()
        openTask = nil
        pipeline.send(.mode(.off, utterance: nil, preroll: false))
        levels.input = 0
        restoreUserText()
        if let open = utterance {
            utterance = nil
            Task { await open.cancel() }
        }
    }

    private func recognitionFailed(_ error: Error) {
        if case .transcriptionUnavailable? = error as? DictationError {
            endSoon(.failed(Self.recognitionUnavailableMessage))
        } else {
            post(notice: Self.misheardNotice)
        }
    }

    // MARK: Pipeline reports

    var isCapturing: Bool {
        utterance != nil && (phase == .listening || phase == .waitingForUser)
    }

    func handle(_ report: VoicePipelineReport) {
        guard !isEnding else { return }
        switch report {
        case .level(let level):
            // A muted microphone shows no level, even from a report that was already on its way.
            guard !isMuted else { return }
            if levels.input != level { levels.input = level }
            if level >= tuning.speechLevel, isCapturing { noteSpeech() }
        case .partial(let text):
            guard isCapturing, !text.isEmpty else { return }
            if textBeforeUtterance == nil { textBeforeUtterance = userText }
            if userText != text { userText = text }
            noteSpeech()
        case .utteranceEnded:
            finishUtterance()
        case .idleRestart:
            guard phase == .listening else { return }
            heardSpeech = false
            applyListeningInput()
        case .bargeIn(let duringPlayback):
            handleBarge(duringPlayback: duringPlayback)
        }
    }

    private func noteSpeech() {
        if !heardSpeech { heardSpeech = true }
        lastActivity = now()
    }

    /// The open utterance came to nothing (cancelled, empty, an echo of the reply): what was shown before it comes back.
    func restoreUserText() {
        guard let before = textBeforeUtterance else { return }
        textBeforeUtterance = nil
        userText = before
    }

    // MARK: Transcribing

    /// Ends the open utterance and turns it into text.
    func finishUtterance() {
        guard let finishing = utterance, phase == .listening || phase == .waitingForUser else { return }
        utterance = nil
        utteranceEpoch += 1
        holding = false
        pipeline.send(.mode(.off, utterance: nil, preroll: false))
        let echo = echoSpoken
        echoSpoken = ""
        let approvalID = utteranceApprovalID
        utteranceApprovalID = nil
        phase = .transcribing
        transcribeTask = Task { [weak self] in
            await self?.transcribe(finishing, echoOf: echo, approvalID: approvalID)
        }
    }

    private func transcribe(_ finishing: any VoiceUtterance, echoOf spoken: String, approvalID: String?) async {
        let text: String
        do {
            text = try await finishing.finish().trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            guard !isEnding, phase == .transcribing else { return }
            if case .transcriptionUnavailable? = error as? DictationError {
                endSoon(.failed(Self.recognitionUnavailableMessage))
            } else {
                restoreUserText()
                post(notice: Self.misheardNotice)
                returnAfterTranscript()
            }
            return
        }
        guard !isEnding, phase != .idle else { return }
        guard phase == .transcribing else {
            if !text.isEmpty { host?.park(text) }
            return
        }
        // A word the server's approval table knows is an answer, not an echo of the spoken prompt.
        let isAnswer = approvalID != nil && VoiceApprovalPhrase.match(text) != nil
        if text.isEmpty || (!isAnswer && !spoken.isEmpty && SpeechEcho.isEcho(text, spoken: spoken, tuning: tuning)) {
            restoreUserText()
            returnAfterTranscript()
            return
        }
        // The recognised text stays on screen (through thinking and speaking) until the user's next words replace it.
        textBeforeUtterance = nil
        userText = text
        if let approvalID {
            await answerByVoice(text, utteranceID: approvalID)
        } else if VoiceStopPhrase.matches(text, phrases: options.stopPhrases) {
            endSoon(.stopPhrase)
        } else {
            await deliver(text)
        }
    }

    /// Back to what the conversation was doing before the words were judged.
    func returnAfterTranscript() {
        guard phase == .transcribing else { return }
        if voiceApprovalCandidate != nil {
            enterWaiting()
        } else if awaitingReply, session != nil {
            resumeReplyPhase()
        } else {
            enterListening()
        }
    }

    private func deliver(_ text: String) async {
        guard let host else { return }
        if host.pendingInput == .approval {
            host.park(text)
            playEarcon(.attention)
            enterWaiting()
            return
        }
        if host.pendingInput != .question, host.isTurnRunning, await !waitForTurnToSettle() {
            guard phase == .transcribing else {
                if phase != .idle { host.park(text) }
                return
            }
            host.park(text)
            post(notice: Self.busyNotice)
            returnAfterTranscript()
            return
        }
        guard phase == .transcribing, !isEnding else {
            if phase != .idle, !isEnding { host.park(text) }
            return
        }
        do {
            try await host.submit(text, origin: .voice(interrupted: bargedLastReply))
        } catch {
            guard phase == .transcribing, !isEnding else { return }
            let message = error.localizedDescription
            post(notice: message.isEmpty ? "Couldn't send that." : message)
            returnAfterTranscript()
            return
        }
        bargedLastReply = false
        await startReply()
    }

    /// Waits for the running turn; false when it did not end in time (or the conversation moved on).
    private func waitForTurnToSettle() async -> Bool {
        let deadline = now() + tuning.busyWait
        while host?.isTurnRunning == true, now() < deadline {
            do { try await sleep(tuning.busyPoll) } catch { return false }
            guard phase == .transcribing, !isEnding else { return false }
        }
        return host?.isTurnRunning != true
    }
}
