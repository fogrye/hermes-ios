import Foundation
import HermesCore

/// The audio routes behind voice conversations (`VoiceServicing`): the two stream sockets, one-shot speech, leases,
/// live-voice status, GPT-Live and Gemini Live sessions, and the configured stop phrases.
extension DashboardClient: VoiceServicing {
    private static let speakTimeout: TimeInterval = 120
    private static let leaseTimeout: TimeInterval = 30
    private static let liveSessionTimeout: TimeInterval = 45

    public func voiceSocketRequest(_ kind: VoiceSocketKind, profile: String?) async throws -> URLRequest {
        try gate.checkOpen()
        let extra = profile?.nonEmpty.map { [URLQueryItem(name: "profile", value: $0)] } ?? []
        var request = URLRequest(url: try await socketURL(path: kind.rawValue, extra: extra))
        request.attachProxyCookies(account.proxyCookies, now: now())
        return request
    }

    public func speak(text: String, profile: String?) async throws -> SpokenAudio {
        struct Envelope: Decodable {
            var dataURL: String?
            var mimeType: String?
            enum CodingKeys: String, CodingKey {
                case dataURL = "data_url"
                case mimeType = "mime_type"
            }
        }
        let call = Call(
            method: .post, path: "/api/audio/speak", query: [profileItem(profile)], body: serializeJSON(["text": text]),
            timeout: Self.speakTimeout, scope: .side
        )
        let envelope: Envelope = try await decoded(call)
        guard let dataURL = envelope.dataURL, let comma = dataURL.firstIndex(of: ","),
              let audio = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])), !audio.isEmpty
        else { throw DashboardError.decoding("speak: no audio") }
        return SpokenAudio(data: audio, mimeType: envelope.mimeType ?? "audio/mpeg")
    }

    public func setSpeechLease(_ lease: String, active: Bool, profile: String?) async throws {
        try await setLease(path: "/api/audio/tts-lease", lease: lease, active: active, profile: profile)
    }

    public func setTranscriptionLease(_ lease: String, active: Bool, profile: String?) async throws {
        try await setLease(path: "/api/audio/stt-lease", lease: lease, active: active, profile: profile)
    }

    private func setLease(path: String, lease: String, active: Bool, profile: String?) async throws {
        let body = try Self.json(["lease": .string(lease), "active": .bool(active)])
        let (data, response) = try await send(Call(
            method: .post, path: path, query: [profileItem(profile)], body: body, timeout: Self.leaseTimeout, scope: .side
        ))
        try Self.ensureSuccess(data, response)
    }

    public func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus {
        struct Envelope: Decodable {
            var mode: String?
            var available: Bool?
            var reason: String?
            var model: String?
            var voice: String?
        }
        do {
            let envelope: Envelope = try await getJSON("/api/audio/voice-live/status", query: [profileItem(profile)])
            return VoiceLiveStatus(
                mode: envelope.mode.flatMap(VoiceChatMode.init(rawValue:)) ?? .chained, available: envelope.available ?? false,
                reason: envelope.reason, model: envelope.model ?? "", voice: envelope.voice ?? ""
            )
        } catch DashboardError.notFound {
            return VoiceLiveStatus(mode: .chained, available: false, reason: nil, model: "", voice: "")
        }
    }

    public func createVoiceLiveSession(
        sdpOffer: String, history: [VoiceLiveHistoryMessage], profile: String?
    ) async throws -> VoiceLiveAnswer {
        struct Envelope: Decodable {
            struct Session: Decodable { var id: String? }
            struct Transport: Decodable { var sdp: String? }
            var session: Session?
            var transport: Transport?
        }
        let body = try Self.json(["sdp": .string(sdpOffer), "history": Self.liveHistory(history)])
        let envelope: Envelope = try await decoded(Call(
            method: .post, path: "/api/audio/voice-live/session", query: [profileItem(profile)], body: body,
            timeout: Self.liveSessionTimeout, scope: .side
        ))
        guard let sdp = envelope.transport?.sdp, !sdp.isEmpty else { throw DashboardError.decoding("voice-live session: no SDP answer") }
        return VoiceLiveAnswer(sessionID: envelope.session?.id, sdp: sdp)
    }

    /// `POST /api/audio/voice-live/session` with `engine: "gemini-live"`: the server mints a single-use token with the
    /// whole setup locked inside; the Gemini key stays on the server.
    public func createGeminiLiveSession(_ request: GeminiLiveSessionRequest, profile: String?) async throws -> GeminiLiveGrant {
        struct Envelope: Decodable {
            var token: String?
            var wsURL: String?
            var model: String?
            var voice: String?
            var greeting: String?
            var resumed: Bool?
            enum CodingKeys: String, CodingKey {
                case token, model, voice, greeting, resumed
                case wsURL = "ws_url"
            }
        }
        var fields: [String: JSONValue] = ["engine": .string(VoiceChatMode.geminiLive.rawValue)]
        if let handle = request.resumeHandle?.nonEmpty {
            fields["resume_handle"] = .string(handle)
        } else if !request.history.isEmpty {
            fields["history"] = Self.liveHistory(request.history)
        }
        if let model = request.model?.nonEmpty { fields["model"] = .string(model) }
        if let voice = request.voice?.nonEmpty { fields["voice"] = .string(voice) }
        if request.noSearch { fields["no_search"] = .bool(true) }
        let envelope: Envelope = try await decoded(Call(
            method: .post, path: "/api/audio/voice-live/session", query: [profileItem(profile)], body: try Self.json(fields),
            timeout: Self.liveSessionTimeout, scope: .side
        ))
        guard let token = envelope.token?.nonEmpty, let model = envelope.model?.nonEmpty,
              let raw = envelope.wsURL, let url = URL(string: raw), url.scheme == "wss"
        else { throw DashboardError.decoding("gemini-live session: no token") }
        return GeminiLiveGrant(
            token: token, webSocketURL: url, model: model, voice: envelope.voice ?? "",
            greeting: envelope.greeting?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", resumed: envelope.resumed ?? false
        )
    }

    /// Earlier chat turns in the Live API's message-item shape (both engines take it).
    private static func liveHistory(_ history: [VoiceLiveHistoryMessage]) -> JSONValue {
        .array(history.map { message in
            .object([
                "type": .string("message"),
                "role": .string(message.role.rawValue),
                "content": .array([.object([
                    "type": .string(message.role == .assistant ? "output_text" : "input_text"),
                    "text": .string(message.text),
                ])]),
            ])
        })
    }

    /// `voice.stop_phrases` of `GET /api/config` (the config object is top-level, like `memory`). Anything unreadable is the
    /// built-in list.
    public func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases {
        struct Config: Decodable {
            struct Voice: Decodable {
                var phrases: [String]?
                init(from decoder: any Decoder) throws {
                    let container = try decoder.container(keyedBy: Key.self)
                    if let list = try? container.decode([String].self, forKey: .stopPhrases) {
                        phrases = list
                    } else if let single = try? container.decode(String.self, forKey: .stopPhrases) {
                        phrases = [single]
                    }
                }
                enum Key: String, CodingKey { case stopPhrases = "stop_phrases" }
            }
            var voice: Voice?
        }
        let config: Config
        do {
            config = try await getJSON("/api/config", query: [profileItem(profile)])
        } catch is DashboardError {
            return .builtIn
        }
        guard let phrases = config.voice?.phrases else { return .builtIn }
        if phrases.isEmpty { return .disabled }
        if phrases == ["stop"] { return .builtIn }
        return .custom(phrases)
    }
}
