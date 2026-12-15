import Foundation
import HermesCore

/// Spoken answers to an approval: the server's plain-text vocabulary, matched on the WHOLE utterance.
///
/// The table is the one the Hermes messaging gateway routes a bare reply through
/// (`gateway/run_busy.py:666-677`, `_plaintext_approval_words`): the English words of
/// `locales/en.yaml` `approval.inputs.{approve,deny,always,session}` and the two thumbs, each mapped to the verb and
/// scope of the `/approve [once|session|always]` / `/deny` slash commands (`gateway/session_commands.py:41`). The
/// gateway lower-cases and trims; speech needs more tolerance for what a recogniser adds, so the utterance is
/// normalised like a stop phrase first (NFKC, lowercase, punctuation → space). A sentence that merely contains a word
/// ("yes, delete everything") never matches.
public enum VoiceApprovalPhrase {
    private static let table: [String: ApprovalChoice] = {
        var words: [String: ApprovalChoice] = ["👍": .once, "👎": .deny]
        let sources: [(ApprovalChoice, [String])] = [
            (.once, ["approve", "yes", "ok", "okay", "confirm", "y"]),
            (.deny, ["deny", "no", "reject", "cancel", "n"]),
            (.always, ["always", "approve always", "always approve"]),
            (.session, ["session", "approve session", "session approve"]),
        ]
        // `setdefault`, as the server: the first list that names a word keeps it.
        for (choice, list) in sources {
            for word in list where words[word] == nil { words[word] = choice }
        }
        return words
    }()

    /// The answer the whole utterance spells, or `nil` when it is anything else.
    public static func match(_ transcript: String) -> ApprovalChoice? {
        let normalized = VoiceStopPhrase.normalize(transcript)
        guard !normalized.isEmpty else { return nil }
        return table[normalized]
    }
}
