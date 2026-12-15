import Foundation
import HermesCore

// Approvals by voice in a live conversation: the voice model is told to ask, and the user's words are judged here with the
// same whole-utterance matcher as the chained engine (`VoiceApprovalPhrase`), never by the model.

/// How the user's words answered an approval.
enum LiveApprovalOutcome {
    case approved
    case denied

    /// What the voice is told (and, for a hand-off answered in place, says).
    var sentence: String {
        switch self {
        case .approved: "The user approved the request. Hermes is continuing."
        case .denied: "The user denied the request, so Hermes will not do it."
        }
    }
}

/// A hand-off the voice model made while an approval waited, held for the user's words.
struct LiveHeldHandOff {
    var id: String
    var action: LiveDelegation
    /// The model's restatement, collapsed (`nil`: it gave none).
    var restated: String?
}

extension LiveVoiceConversation {
    public var awaitsVoiceApproval: Bool { promptedApprovalID != nil && !isMuted }

    /// The approval to voice now: only while the setting is on and the chat reports one.
    var pendingApprovalPrompt: VoiceApprovalPrompt? {
        guard options.approveByVoice, let host, host.pendingInput == .approval else { return nil }
        return host.pendingApproval
    }

    /// Tells the voice to ask once per approval; forgets it when the approval is gone.
    func syncApprovalPrompt() {
        guard let prompt = pendingApprovalPrompt else {
            // Settled elsewhere (the card, the turn's end): a question not yet said is dropped.
            if promptedApprovalID != nil { transport.approvalClosed(approved: nil) }
            promptedApprovalID = nil
            answeredApprovalID = nil
            return
        }
        guard promptedApprovalID != prompt.id, answeredApprovalID != prompt.id else { return }
        promptedApprovalID = prompt.id
        transport.askApproval(prompt.summary)
    }

    /// `words` was the user's whole utterance: when it answers the approval that was pending when it began, answers it and
    /// returns the outcome. `nil` when it is anything else (nothing is answered). `needsUtterance: false` is for words that
    /// are not a transcribed utterance (a hand-off's restatement), which cannot tell when they began.
    func answerApproval(byWords words: String, needsUtterance: Bool = true) -> LiveApprovalOutcome? {
        guard let host, let prompt = pendingApprovalPrompt, !needsUtterance || utteranceApprovalID == prompt.id,
              let choice = VoiceApprovalPhrase.match(words),
              prompt.choices.isEmpty || prompt.choices.contains(choice)
        else { return nil }
        guard host.answerApproval(choice, requestID: prompt.id) else { return nil }
        answeredApprovalID = prompt.id
        promptedApprovalID = nil
        return choice == .deny ? .denied : .approved
    }

    // MARK: Hand-offs made while an approval waits

    /// Gemini's persona hands every request to Hermes, the user's "approve" included, and its transcript of the user can
    /// come after the hand-off. Taken at once, the word would interrupt the very turn that waits for it. It is held until the
    /// user's words are judged: if they answer the approval the hand-off is dropped, otherwise it runs.
    func holdHandOff(_ held: LiveHeldHandOff) {
        heldHandOff = held
        holdTask?.cancel()
        let sleep = self.sleep
        let wait = tuning.liveApprovalHold
        holdTask = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            self?.handOffHoldExpired()
        }
    }

    private func handOffHoldExpired() {
        holdTask = nil
        // Words still being judged settle it.
        guard isActive, userUtterance.isEmpty, let held = heldHandOff else { return }
        // Gemini never transcribed the user: the restatement that is only an answer word is the answer.
        if let words = held.restated, let outcome = answerApproval(byWords: words, needsUtterance: false) {
            heldHandOff = nil
            transport.approvalClosed(approved: outcome == .approved)
            return
        }
        releaseHandOff()
    }

    /// The held hand-off was not the answer: it runs now. (A bare answer word is dropped: the approval it answered was
    /// settled meanwhile, on the card.)
    func releaseHandOff() {
        holdTask?.cancel()
        holdTask = nil
        guard let held = heldHandOff else { return }
        heldHandOff = nil
        if let words = held.restated, VoiceApprovalPhrase.match(words) != nil { return }
        delegate(id: held.id, held.action, released: true)
    }

    /// The held hand-off was the answer (or the session is over): it never runs.
    func dropHeldHandOff() {
        holdTask?.cancel()
        holdTask = nil
        heldHandOff = nil
    }
}
