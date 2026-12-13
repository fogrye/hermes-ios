import Foundation
import HermesCore

/// One piece of the live transcript (`LiveTranscriptFragment` in `voice-live.ts`).
public struct LiveTranscriptFragment: Hashable, Sendable {
    public enum Speaker: Hashable, Sendable { case user, assistant }

    public var speaker: Speaker
    public var text: String
    public var startMs: Int
    public var endMs: Int

    public init(speaker: Speaker, text: String, startMs: Int = 0, endMs: Int = 0) {
        self.speaker = speaker
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// Inbound data-channel events the conversation reacts to. Unknown types decode to `nil`.
public enum LiveInboundEvent: Hashable, Sendable {
    case sessionStarted(id: String?)
    case transcript(LiveTranscriptFragment)
    case delegationCreated(id: String)
    case error(message: String)
    case sessionClosed(reason: String, usageSeconds: Double?)
}

/// Builds the outbound data-channel events; `event_id` is `<prefix>_<counter>` with one counter per session.
public struct LiveEventEncoder: Sendable {
    public private(set) var counter = 0
    public let limit: Int

    public init(limit: Int = VoiceTuning.standard.liveCommentaryLimit) {
        self.limit = limit
    }

    /// `session.close`.
    public static let closeEvent = #"{"type":"session.close"}"#

    private mutating func nextEventID(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)_\(counter)"
    }

    private static func json(_ value: String?) -> Any {
        value.map { $0 as Any } ?? NSNull()
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "{}"
        }
        return (String(bytes: data, encoding: .utf8) ?? "")
    }

    /// Quiet progress for the live model; `nil` for blank content.
    public mutating func think(delegationID: String?, content: String) -> String? {
        let text = String(LiveVoiceProtocol.collapse(content).prefix(limit))
        guard !text.isEmpty else { return nil }
        return Self.encode([
            "type": "session.thinking.append", "content": text,
            "delegation_id": Self.json(delegationID), "event_id": nextEventID("think")
        ])
    }

    /// A result the voice should say aloud, one event per chunk.
    public mutating func speak(delegationID: String?, content: String) -> [String] {
        LiveVoiceProtocol.chunkForCommentary(content, limit: limit).map { chunk in
            Self.encode([
                "type": "session.commentary.append", "content": chunk,
                "delegation_id": Self.json(delegationID), "event_id": nextEventID("say")
            ])
        }
    }

    /// Session-wide steering; `nil` for blank content.
    public mutating func instruct(_ content: String) -> String? {
        let text = String(content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        guard !text.isEmpty else { return nil }
        return Self.encode([
            "type": "session.instructions.append", "content": text,
            "delegation_id": NSNull(), "event_id": nextEventID("instr")
        ])
    }

    public mutating func mute(_ muted: Bool) -> String {
        Self.encode([
            "type": muted ? "session.input_audio.mute" : "session.input_audio.unmute",
            "event_id": nextEventID(muted ? "mute" : "unmute")
        ])
    }
}

/// Pure helpers of the GPT-Live conversation: ports of `lib/voice-live.ts` and `use-voice-live-conversation.ts`.
public enum LiveVoiceProtocol {
    /// Error code the vendor sends for late appends after our own close; expected noise.
    static let ignoredErrorCode = "context_injection_incomplete"

    /// Collapses every whitespace run to one space and trims.
    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: Inbound

    public static func decode(_ raw: String) -> LiveInboundEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
              let event = object as? [String: Any],
              let type = event["type"] as? String else { return nil }
        switch type {
        case "session.started":
            return .sessionStarted(id: (event["session"] as? [String: Any])?["id"] as? String)
        case "session.input_transcript.delta", "session.output_transcript.delta":
            let fragment = LiveTranscriptFragment(
                speaker: type == "session.input_transcript.delta" ? .user : .assistant,
                text: event["delta"] as? String ?? "",
                startMs: Int((event["start_ms"] as? NSNumber)?.doubleValue ?? 0),
                endMs: Int((event["end_ms"] as? NSNumber)?.doubleValue ?? 0)
            )
            return .transcript(fragment)
        case "session.delegation.created":
            guard let id = (event["delegation"] as? [String: Any])?["id"] as? String, !id.isEmpty else { return nil }
            return .delegationCreated(id: id)
        case "error":
            let error = event["error"] as? [String: Any]
            if (error?["code"] as? String) == ignoredErrorCode { return nil }
            return .error(message: error?["message"] as? String ?? "GPT-Live error")
        case "session.closed":
            let seconds = ((event["usage"] as? [String: Any])?["seconds"] as? NSNumber)?.doubleValue
            return .sessionClosed(reason: event["reason"] as? String ?? "closed", usageSeconds: seconds)
        default:
            return nil
        }
    }

    // MARK: Text

    /// Splits a reply into append-sized chunks on sentence boundaries.
    public static func chunkForCommentary(_ text: String, limit: Int = VoiceTuning.standard.liveCommentaryLimit) -> [String] {
        let clean = collapse(text)
        guard !clean.isEmpty else { return [] }
        guard clean.count > limit else { return [clean] }
        var chunks: [String] = []
        var current = ""
        for sentence in sentences(of: clean) {
            if sentence.count > limit {
                if !current.isEmpty {
                    chunks.append(current)
                    current = ""
                }
                let characters = Array(sentence)
                for start in stride(from: 0, to: characters.count, by: limit) {
                    chunks.append(String(characters[start..<min(start + limit, characters.count)]))
                }
                continue
            }
            let candidate = current.isEmpty ? sentence : "\(current) \(sentence)"
            if candidate.count > limit {
                chunks.append(current)
                current = sentence
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// `text.split(/(?<=[.!?])\s+/)` for already whitespace-collapsed text.
    private static func sentences(of clean: String) -> [String] {
        var out: [String] = []
        var current = ""
        for word in clean.split(separator: " ") {
            if current.isEmpty {
                current = String(word)
            } else if let last = current.last, ".!?".contains(last) {
                out.append(current)
                current = String(word)
            } else {
                current += " \(word)"
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Seed history for a new Live session: the most recent text turns within the message and character budgets.
    public static func toLiveHistory(
        _ messages: [VoiceLiveHistoryMessage],
        tuning: VoiceTuning = .standard
    ) -> [VoiceLiveHistoryMessage] {
        var out: [VoiceLiveHistoryMessage] = []
        var budget = tuning.liveHistoryMaxChars
        for message in messages.reversed() {
            let text = String(collapse(message.text).prefix(tuning.liveHistoryMessageChars))
            if text.isEmpty { continue }
            if out.count >= tuning.liveHistoryMaxMessages || budget - text.count < 0 { break }
            budget -= text.count
            out.insert(VoiceLiveHistoryMessage(role: message.role, text: text), at: 0)
        }
        return out
    }

    /// `prompt` is what the user last said (the persisted user row); `context` the recent spoken exchange that
    /// rides the model input only.
    public static func delegationPrompt(_ fragments: [LiveTranscriptFragment]) -> (context: String, prompt: String) {
        var turns: [(speaker: LiveTranscriptFragment.Speaker, text: String)] = []
        for fragment in fragments {
            if let last = turns.last, last.speaker == fragment.speaker {
                turns[turns.count - 1].text += fragment.text
            } else {
                turns.append((fragment.speaker, fragment.text))
            }
        }
        let lastUser = turns.last { $0.speaker == .user }
        let prompt = collapse(lastUser?.text ?? "")
        let lines = turns.map { turn -> String in
            "\(turn.speaker == .user ? "User" : "Voice assistant"): \(collapse(turn.text))"
        }
        let transcript = lines.filter { !$0.hasSuffix(": ") }.joined(separator: "\n")
        return (transcript, prompt.isEmpty ? String(transcript.suffix(400)) : prompt)
    }

    /// Body of the session-end notice. `connection_lost` and `closed` are our own machine reasons; a blank reason
    /// has no wording of its own; any other reason is server-sent and passes through verbatim.
    public static func endedMessage(reason: String, usageSeconds: Double?) -> String {
        var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "connection_lost" {
            text = "The connection was lost."
        } else if text == "closed" || text.isEmpty {
            text = "The voice session ended."
        }
        if let usageSeconds { text += " (\(Int(usageSeconds.rounded()))s)" }
        return text
    }
}
