import Foundation
import HermesCore

/// Spoken stop-word detection: port of Desktop's `voice-stop-word.ts`. Matches only when the WHOLE utterance is a
/// stop command (optionally addressed to Hermes), so "stop the docker container" is never swallowed.
public enum VoiceStopPhrase {
    private static let builtIn: [String] = [
        "stop", "stop listening", "stop it", "stop please", "please stop", "stop stop", "that is all", "that's all",
        "never mind", "nevermind", "end conversation", "end the conversation", "goodbye", "good bye", "bye", "cancel",
    ]

    private static let addressPrefixes = ["hey hermes", "hey hermes,", "hermes", "hermes,", "ok", "okay", "hey"]

    private static let defaultPhrases = builtIn.map(normalize)

    /// True when the entire utterance is a stop command under `phrases`.
    public static func matches(_ transcript: String, phrases: VoiceStopPhrases) -> Bool {
        guard !transcript.isEmpty else { return false }
        let candidates: [String]
        switch phrases {
        case .disabled:
            return false
        case .custom(let custom):
            candidates = custom.map(normalize).filter { !$0.isEmpty }
        case .builtIn:
            candidates = defaultPhrases
        }
        guard !candidates.isEmpty else { return false }
        let normalized = normalize(transcript)
        guard !normalized.isEmpty else { return false }
        return candidates.contains(normalized) || candidates.contains(stripAddress(normalized))
    }

    /// Unicode-compose (NFKC), lowercase, punctuation of any script → space, collapse whitespace.
    static func normalize(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .lowercased()
            .replacingOccurrences(of: #"\p{P}+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripAddress(_ text: String) -> String {
        for prefix in addressPrefixes where text != prefix && text.hasPrefix("\(prefix) ") {
            return String(text.dropFirst(prefix.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}
