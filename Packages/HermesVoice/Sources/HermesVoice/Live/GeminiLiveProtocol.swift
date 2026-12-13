import Foundation

/// The Gemini Live WebSocket dialect (`BidiGenerateContentConstrained`): pure encoding and decoding. Port of the frame
/// handling in Hermes Desktop's `gemini-live.ts`.
enum GeminiLiveProtocol {
    static let outputSampleRate = 24_000.0

    struct FunctionCall: Hashable {
        var id: String?
        var name: String
        var args: [String: String]
    }

    struct AudioChunk: Hashable {
        var pcm: Data
        var sampleRate: Double
    }

    /// One server frame; every field is optional and several may arrive together.
    struct ServerFrame: Hashable {
        var setupComplete = false
        var resumeHandle: String?
        var goAway = false
        var functionCalls: [FunctionCall] = []
        var cancelledCallIDs: [String] = []
        var interrupted = false
        var turnComplete = false
        var hasModelTurn = false
        var audio: [AudioChunk] = []
        var inputTranscript: String?
        var outputTranscript: String?
    }

    // MARK: Inbound

    static func decode(_ data: Data) -> ServerFrame? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var frame = ServerFrame()
        frame.setupComplete = object["setupComplete"] != nil
        if let update = object["sessionResumptionUpdate"] as? [String: Any], update["resumable"] as? Bool == true,
           let handle = update["newHandle"] as? String, !handle.isEmpty {
            frame.resumeHandle = handle
        }
        frame.goAway = object["goAway"] != nil
        if let calls = (object["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] {
            frame.functionCalls = calls.compactMap { call in
                guard let name = call["name"] as? String else { return nil }
                let args = (call["args"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
                return FunctionCall(id: call["id"] as? String, name: name, args: args)
            }
        }
        frame.cancelledCallIDs = (object["toolCallCancellation"] as? [String: Any])?["ids"] as? [String] ?? []
        if let content = object["serverContent"] as? [String: Any] {
            frame.interrupted = content["interrupted"] as? Bool == true
            frame.turnComplete = content["turnComplete"] as? Bool == true
            frame.inputTranscript = (content["inputTranscription"] as? [String: Any])?["text"] as? String
            frame.outputTranscript = (content["outputTranscription"] as? [String: Any])?["text"] as? String
            if let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] {
                frame.hasModelTurn = true
                frame.audio = parts.compactMap { part in
                    guard let inline = part["inlineData"] as? [String: Any],
                          let mime = inline["mimeType"] as? String, mime.hasPrefix("audio/pcm"),
                          let base64 = inline["data"] as? String, let pcm = Data(base64Encoded: base64), !pcm.isEmpty
                    else { return nil }
                    return AudioChunk(pcm: pcm, sampleRate: sampleRate(of: mime) ?? outputSampleRate)
                }
            }
        }
        return frame
    }

    /// `audio/pcm;rate=24000` → 24000.
    static func sampleRate(of mime: String) -> Double? {
        guard let range = mime.range(of: "rate=") else { return nil }
        let digits = mime[range.upperBound...].prefix { $0.isNumber }
        return Double(digits).flatMap { $0 > 0 ? $0 : nil }
    }

    // MARK: Outbound

    static func setup(model: String) -> String {
        encode(["setup": ["model": model.hasPrefix("models/") ? model : "models/\(model)"]])
    }

    static func audio(_ pcm: Data, sampleRate: Int) -> String {
        encode(["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=\(sampleRate)"]]])
    }

    static let audioStreamEnd = encode(["realtimeInput": ["audioStreamEnd": true]])

    /// Text that asks for a model turn (a result to say, an instruction).
    static func text(_ text: String) -> String {
        encode(["realtimeInput": ["text": text]])
    }

    /// Context appended without asking for a response (`turnComplete: false`).
    static func context(_ text: String) -> String {
        encode(["clientContent": ["turnComplete": false, "turns": [["role": "user", "parts": [["text": text]]]]]])
    }

    /// A tool answer. `SILENT` scheduling: the model already acknowledged aloud; a spoken turn on the receipt would be
    /// filled with "<no speech>" or a guessed answer.
    static func toolResponse(id: String, name: String, response: [String: String]) -> String {
        encode(["toolResponse": ["functionResponses": [["id": id, "name": name, "response": response]]]])
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(bytes: data, encoding: .utf8) ?? "{}"
    }

    // MARK: Close

    struct CloseVerdict: Hashable {
        /// Reconnecting cannot help (quota, a refused key or token, a malformed setup).
        var final: Bool
        var quota: Bool
        var message: String
    }

    static func isQuota(_ text: String) -> Bool {
        text.range(of: #"quota|rate limit|resource.?exhausted|billing"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func classifyClose(code: Int?, reason: String) -> CloseVerdict {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let quota = isQuota(reason)
        var message = reason.isEmpty ? "Gemini closed the call." : "Gemini closed the call: \(reason)"
        if quota {
            message = "This Gemini key is out of quota for this model. Check billing at aistudio.google.com."
        } else if code == 1008,
                  reason.range(of: #"api key|permission|auth|token"#, options: [.regularExpression, .caseInsensitive]) != nil {
            message = "Gemini rejected the key or token: \(reason)"
        }
        return CloseVerdict(final: quota || code == 1008 || code == 1007, quota: quota, message: message)
    }
}

/// Gemini's output transcription cleaned to the words the voice said. While calling a tool Gemini sometimes transcribes
/// the call itself, glued to stray non-ASCII characters (`াবাদcall:ask_hermes{request:What's…`), possibly split over
/// chunks; `<no speech>` tokens are dropped too. Port of Desktop's `gemini-live-captions.ts`.
struct GeminiCaptionFilter {
    // Matched per scalar with simple ASCII word boundaries, as JavaScript does: the glued prefix is non-ASCII letters
    // and combining marks, which would otherwise merge with the punctuation before them into one grapheme.
    private let noSpeech = #/(?i)<no speech>(\{[^}]*\})?/#
    /// A tool call with its glued prefix, up to its `}` or the end (still open).
    private let toolCall = #/(?i)[^\s\x00-\x7F]*\bcall:\s*[a-z_]+\s*\{[^}]*(\}|$)/#
        .wordBoundaryKind(.simple).asciiOnlyWordCharacters().matchingSemantics(.unicodeScalar)
    /// The end of a chunk where a tool call may be starting: held back.
    private let partialCall = #/(?i)[^\s\x00-\x7F]*\bcall(:\s*[a-z_]*\s*)?$/#
        .wordBoundaryKind(.simple).asciiOnlyWordCharacters().matchingSemantics(.unicodeScalar)
    private static let openLeakMaxChars = 200

    private var open = false
    private var openChars = 0
    private var held = ""

    /// The spoken text of one chunk; `withAudio`: it came with model audio (speech), which ends an open leak.
    mutating func push(_ chunk: String, withAudio: Bool) -> String {
        var text = held + chunk
        held = ""
        if open { text = leakTail(text, chunkChars: chunk.count, withAudio: withAudio) }
        text = text.replacing(noSpeech, with: "")
        var stillOpen = open
        text = text.replacing(toolCall) { match in
            // `(\}|$)` matched the end, not a brace: the call is still open.
            stillOpen = match.output.1.isEmpty
            openChars = match.output.0.count
            return ""
        }
        open = stillOpen
        if !open, let partial = text.firstMatch(of: partialCall) {
            // Scalar slices: the match may start inside a grapheme (a combining mark after punctuation).
            held = String(text.unicodeScalars[partial.range])
            text = String(text.unicodeScalars[..<partial.range.lowerBound])
        }
        return text
    }

    /// The turn ended: whatever was held is speech after all.
    mutating func end() -> String {
        let rest = held
        reset()
        return rest.replacing(noSpeech, with: "")
    }

    mutating func reset() {
        open = false
        openChars = 0
        held = ""
    }

    private mutating func leakTail(_ text: String, chunkChars: Int, withAudio: Bool) -> String {
        if let close = text.firstIndex(of: "}") {
            open = false
            return String(text[text.index(after: close)...])
        }
        openChars += chunkChars
        if withAudio || openChars > Self.openLeakMaxChars {
            open = false
            return withAudio ? text : ""
        }
        return ""
    }
}
