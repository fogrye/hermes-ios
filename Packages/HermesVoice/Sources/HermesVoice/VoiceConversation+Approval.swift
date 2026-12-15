import Foundation
import HermesCore

/// Where one approval stands in the voice flow.
struct ApprovalVoice: Equatable {
    var id: String
    /// The spoken prompt (or the re-prompt) is still playing: nothing is listened to yet.
    var speaking = false
    /// "Say approve or deny, or tap the card." was said once; later misses are ignored silently.
    var reprompted = false
}

// Answering an approval by voice: a spoken prompt, then the next whole utterance is matched against the server's plain-text
// approval words (`VoiceApprovalPhrase`). Nothing else ever approves; the card stays answerable by tap.
extension VoiceConversation {
    static let approvalRepromptText = "Say approve or deny, or tap the card."

    static func approvalPromptText(_ summary: String) -> String {
        "Hermes wants to \(summary). Say approve or deny."
    }

    public var awaitsVoiceApproval: Bool { approval != nil && !isMuted }

    /// The approval to ask about by voice now.
    var voiceApprovalCandidate: VoiceApprovalPrompt? {
        guard options.approveByVoice, let host, host.pendingInput == .approval else { return nil }
        return host.pendingApproval
    }

    /// Follows the pending approval: a new one is asked about, a vanished one is forgotten.
    func syncApprovalVoice() {
        guard let prompt = voiceApprovalCandidate else {
            dropApprovalVoice()
            answeredApprovalID = nil
            return
        }
        guard approval?.id != prompt.id, answeredApprovalID != prompt.id else { return }
        dropApprovalVoice()
        discardUtterance()
        approval = ApprovalVoice(id: prompt.id)
        speakApproval(Self.approvalPromptText(prompt.summary))
    }

    /// Forgets the approval being voiced (answered, answered elsewhere, or gone) and silences its prompt.
    func dropApprovalVoice() {
        let wasSpeaking = approval?.speaking == true
        approval = nil
        cancelApprovalSpeech()
        if wasSpeaking { audio.stopPlayback() }
    }

    func cancelApprovalSpeech() {
        approvalEpoch += 1
        approvalTask?.cancel()
        approvalTask = nil
        guard let closing = approvalSession else { return }
        approvalSession = nil
        Task { await closing.stop() }
    }

    /// Says `text` through the speaker (its own session: the reply's stays open); listening starts when it has been said.
    func speakApproval(_ text: String) {
        cancelApprovalSpeech()
        approval?.speaking = true
        echoSpoken = text
        let epoch = approvalEpoch
        let spoken = SpeechText.sanitize(text)
        approvalTask = Task { [weak self] in
            guard let self else { return }
            let opened = await speaker.begin()
            guard approvalEpoch == epoch, !isEnding else {
                await opened.stop()
                return
            }
            approvalSession = opened
            let output = opened.output()
            await opened.append(spoken)
            await opened.finish()
            loop: for await event in output {
                guard approvalEpoch == epoch, !isEnding else { return }
                switch event {
                case .audio(let pcm, let sampleRate):
                    audio.play(pcm, sampleRate: sampleRate)
                case .finished:
                    await audio.drained()
                    break loop
                case .failed:
                    break loop
                }
            }
            guard approvalEpoch == epoch, !isEnding else { return }
            approvalSession = nil
            approvalTask = nil
            approval?.speaking = false
            if phase == .waitingForUser { applyWaitingInput() }
        }
    }

    /// The utterance that was open for `id` ended with `text`.
    func answerByVoice(_ text: String, utteranceID id: String) async {
        guard let host else { return }
        guard approval?.id == id, host.pendingInput == .approval, let pending = host.pendingApproval, pending.id == id else {
            // The request was answered elsewhere or another one arrived since the utterance began: never answer for it.
            returnAfterTranscript()
            return
        }
        if let choice = VoiceApprovalPhrase.match(text), pending.choices.isEmpty || pending.choices.contains(choice) {
            dropApprovalVoice()
            answeredApprovalID = id
            guard host.answerApproval(choice, requestID: id) else {
                returnAfterTranscript()
                return
            }
            playEarcon(choice == .deny ? .ended : .listening)
            returnAfterTranscript()
            return
        }
        if VoiceStopPhrase.matches(text, phrases: options.stopPhrases) {
            endSoon(.stopPhrase)
            return
        }
        if var current = approval, !current.reprompted {
            current.reprompted = true
            approval = current
            speakApproval(Self.approvalRepromptText)
        }
        returnAfterTranscript()
    }
}
