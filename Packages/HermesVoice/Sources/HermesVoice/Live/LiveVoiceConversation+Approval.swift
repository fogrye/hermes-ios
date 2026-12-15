import Foundation
import HermesCore

// Approvals by voice in a live conversation: the voice model is told to ask, and the user's words are judged here with the
// same whole-utterance matcher as the chained engine (`VoiceApprovalPhrase`), never by the model.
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
            promptedApprovalID = nil
            answeredApprovalID = nil
            return
        }
        guard promptedApprovalID != prompt.id, answeredApprovalID != prompt.id else { return }
        promptedApprovalID = prompt.id
        transport.instruct(
            "Hermes needs the user's approval to \(prompt.summary). Ask the user to say approve or deny, "
                + "then wait for their answer. Do not answer for them."
        )
    }

    /// `words` was the user's whole utterance: when it answers the approval that was pending when it began, answers it and
    /// returns what to tell the voice. `nil` when it is anything else (nothing is answered).
    func answerApproval(byWords words: String) -> String? {
        guard let host, let prompt = pendingApprovalPrompt, utteranceApprovalID == prompt.id,
              let choice = VoiceApprovalPhrase.match(words),
              prompt.choices.isEmpty || prompt.choices.contains(choice)
        else { return nil }
        guard host.answerApproval(choice, requestID: prompt.id) else { return nil }
        answeredApprovalID = prompt.id
        promptedApprovalID = nil
        return choice == .deny
            ? "The user denied the request, so Hermes will not do it."
            : "The user approved the request. Hermes is continuing."
    }
}
