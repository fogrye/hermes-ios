#if DEBUG
import Foundation
import HermesCore

/// UI-test Gemini Live (`HERMES_UITEST_GEMINI_WS`): the server answers as if Gemini Live were configured, and the minted
/// grant points at a local mock of Google's Live WebSocket (`scripts/mock/mock_gemini_live.py`) instead of Google. Every
/// other call goes to the real server. Debug builds only.
struct MockGeminiService: VoiceServicing {
    let base: any VoiceServicing
    /// The mock's `ws://` URL; its path picks the mock's scenario.
    let url: URL

    func voiceSocketRequest(_ kind: VoiceSocketKind, profile: String?) async throws -> URLRequest {
        try await base.voiceSocketRequest(kind, profile: profile)
    }

    func speak(text: String, profile: String?) async throws -> SpokenAudio {
        try await base.speak(text: text, profile: profile)
    }

    func setSpeechLease(_ lease: String, active: Bool, profile: String?) async throws {
        try await base.setSpeechLease(lease, active: active, profile: profile)
    }

    func setTranscriptionLease(_ lease: String, active: Bool, profile: String?) async throws {
        try await base.setTranscriptionLease(lease, active: active, profile: profile)
    }

    func voiceLiveStatus(profile: String?) async throws -> VoiceLiveStatus {
        VoiceLiveStatus(mode: .geminiLive, available: true, reason: nil, model: "mock-gemini", voice: "Kore")
    }

    func createVoiceLiveSession(sdpOffer: String, history: [VoiceLiveHistoryMessage], profile: String?) async throws -> VoiceLiveAnswer {
        try await base.createVoiceLiveSession(sdpOffer: sdpOffer, history: history, profile: profile)
    }

    func createGeminiLiveSession(_ request: GeminiLiveSessionRequest, profile: String?) async throws -> GeminiLiveGrant {
        GeminiLiveGrant(token: "auth_tokens/mock", webSocketURL: url, model: "mock-gemini", voice: "Kore", greeting: "", resumed: false)
    }

    func voiceStopPhrases(profile: String?) async throws -> VoiceStopPhrases {
        try await base.voiceStopPhrases(profile: profile)
    }
}
#endif
