import Foundation

/// Where a prompt came from; decides the extra `prompt.submit` parameters.
public enum PromptOrigin: Hashable, Sendable {
    case typed
    /// A chained voice turn (`voice_turn: true`); `interrupted` = the user barged into the previous spoken reply.
    case voice(interrupted: Bool)
    /// A live-voice delegation, GPT-Live or Gemini Live (`surface: "voice-live"`, `voice_context`).
    case voiceLive(context: String)
}

/// The voice chat mode the server resolved for the next conversation (`voice.voice_chat_mode`, `auto` resolved).
/// Engines this app does not drive (Grok, ElevenLabs) read as `chained`.
public enum VoiceChatMode: String, Hashable, Sendable {
    case chained
    case gptLive = "gpt-live"
    case geminiLive = "gemini-live"

    /// The engine's name in notices; `nil` for the chained loop.
    public var liveEngineName: String? {
        switch self {
        case .chained: nil
        case .gptLive: "GPT-Live"
        case .geminiLive: "Gemini Live"
        }
    }
}

/// `GET /api/audio/voice-live/status`.
public struct VoiceLiveStatus: Hashable, Sendable {
    public var mode: VoiceChatMode
    public var available: Bool
    public var reason: String?
    public var model: String
    public var voice: String

    public init(mode: VoiceChatMode, available: Bool, reason: String?, model: String, voice: String) {
        self.mode = mode
        self.available = available
        self.reason = reason
        self.model = model
        self.voice = voice
    }
}

/// The server's answer to a GPT-Live offer.
public struct VoiceLiveAnswer: Hashable, Sendable {
    public var sessionID: String?
    public var sdp: String

    public init(sessionID: String?, sdp: String) {
        self.sessionID = sessionID
        self.sdp = sdp
    }
}

/// `POST /api/audio/voice-live/session` with `engine: "gemini-live"`: what a fresh token is minted for.
public struct GeminiLiveSessionRequest: Hashable, Sendable {
    /// Seeds a fresh session; ignored by the server when `resumeHandle` is set.
    public var history: [VoiceLiveHistoryMessage]
    public var resumeHandle: String?
    /// A model other than the configured one (the quota fallback).
    public var model: String?
    public var voice: String?
    /// Leave Google Search grounding out of the setup (the first quota fallback).
    public var noSearch: Bool

    public init(
        history: [VoiceLiveHistoryMessage] = [],
        resumeHandle: String? = nil,
        model: String? = nil,
        voice: String? = nil,
        noSearch: Bool = false
    ) {
        self.history = history
        self.resumeHandle = resumeHandle
        self.model = model
        self.voice = voice
        self.noSearch = noSearch
    }
}

/// A single-use Gemini Live token minted by the server, with the setup (persona, tools, voice) locked inside it.
public struct GeminiLiveGrant: Hashable, Sendable {
    public var token: String
    /// The `BidiGenerateContentConstrained` WebSocket endpoint; the token goes in its `access_token` query.
    public var webSocketURL: URL
    public var model: String
    public var voice: String
    /// `voice.greeting`'s line, `""` when off.
    public var greeting: String
    public var resumed: Bool

    public init(token: String, webSocketURL: URL, model: String, voice: String, greeting: String, resumed: Bool) {
        self.token = token
        self.webSocketURL = webSocketURL
        self.model = model
        self.voice = voice
        self.greeting = greeting
        self.resumed = resumed
    }
}

/// One earlier message seeded into a live session.
public struct VoiceLiveHistoryMessage: Hashable, Sendable {
    public enum Role: String, Sendable {
        case user
        case assistant
    }

    public var role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

/// Encoded speech returned by `POST /api/audio/speak`.
public struct SpokenAudio: Hashable, Sendable {
    public var data: Data
    public var mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

/// The two audio WebSockets; the raw value is the path.
public enum VoiceSocketKind: String, Sendable {
    case speak = "/api/audio/speak-stream"
    case transcribe = "/api/audio/transcribe-stream"
}

/// `voice.stop_phrases` of the profile's config.
public enum VoiceStopPhrases: Hashable, Sendable {
    /// Absent, or the default `["stop"]`.
    case builtIn
    case custom([String])
    /// `[]`.
    case disabled
}

/// The server's audio routes behind voice conversations.
public protocol VoiceServicing: Sendable {
    /// A fresh authenticated upgrade request for one audio socket (single-use ticket where the credential needs it).
    func voiceSocketRequest(_ kind: VoiceSocketKind, profile: String?) async throws -> URLRequest
    func speak(text: String, profile: String?) async throws -> SpokenAudio
    func setSpeechLease(_ lease: String, active: Bool, profile: String?) async throws
    func setTranscriptionLease(_ lease: String, active: Bool, profile: String?) async throws
    func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus
    func createVoiceLiveSession(sdpOffer: String, history: [VoiceLiveHistoryMessage], profile: String?) async throws -> VoiceLiveAnswer
    func createGeminiLiveSession(_ request: GeminiLiveSessionRequest, profile: String?) async throws -> GeminiLiveGrant
    func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases
}
