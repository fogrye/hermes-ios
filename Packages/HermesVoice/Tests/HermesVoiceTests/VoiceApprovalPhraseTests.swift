import Foundation
import HermesCore
import Testing

@testable import HermesVoice

/// The server's plain-text approval vocabulary (`gateway/run_busy.py:666-677`, `locales/en.yaml` `approval.inputs.*`).
struct VoiceApprovalPhraseTests {
    @Test(arguments: [
        ("approve", ApprovalChoice.once), ("yes", .once), ("ok", .once), ("okay", .once), ("confirm", .once), ("y", .once),
        ("deny", .deny), ("no", .deny), ("reject", .deny), ("cancel", .deny), ("n", .deny),
        ("always", .always), ("approve always", .always), ("always approve", .always),
        ("session", .session), ("approve session", .session), ("session approve", .session),
        ("👍", .once), ("👎", .deny),
    ])
    func acceptedForms(word: String, choice: ApprovalChoice) {
        #expect(VoiceApprovalPhrase.match(word) == choice)
    }

    @Test(arguments: ["Approve.", "  YES!  ", "Yes,", "“Approve”", "Approve  Session.", "Always, approve", "NO?", "Okay…"])
    func caseAndPunctuationAreIgnored(spoken: String) {
        #expect(VoiceApprovalPhrase.match(spoken) != nil)
    }

    @Test(arguments: [
        "yes please", "yes, delete everything", "I approve", "do not approve", "no way", "approve it", "approve once",
        "yes yes", "sure", "go ahead", "stop", "approve or deny", "hey hermes approve", "", "   ", "?", "once", "allow",
    ])
    func sentencesAndNearMissesNeverMatch(spoken: String) {
        #expect(VoiceApprovalPhrase.match(spoken) == nil)
    }
}
