import Foundation

/// Where a prompt came from; decides the extra `prompt.submit` parameters.
public enum PromptOrigin: Hashable, Sendable {
    case typed
    /// A chained voice turn (`voice_turn: true`); `interrupted` = the user barged into the previous spoken reply.
    case voice(interrupted: Bool)
    /// A GPT-Live delegation (`surface: "voice-live"`, `voice_context`).
    case voiceLive(context: String)
}

/// The server's `voice.voice_chat_mode`.
public enum VoiceChatMode: String, Hashable, Sendable {
    case chained
    case gptLive = "gpt-live"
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

/// One earlier message seeded into a GPT-Live session.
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
    func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases
}
