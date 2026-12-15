import Foundation

enum GeminiLiveError: LocalizedError {
    case setupTimedOut
    case setupClosed
    case closed(GeminiLiveProtocol.CloseVerdict)

    var errorDescription: String? {
        switch self {
        case .setupTimedOut: "Gemini did not answer the call setup in time."
        case .setupClosed: "Gemini closed the call during setup."
        case .closed(let verdict): verdict.message
        }
    }

    static func verdict(for error: any Error) -> GeminiLiveProtocol.CloseVerdict {
        switch error {
        case Self.closed(let verdict):
            return verdict
        case VoiceSocketError.closedByServer(let code, let reason):
            return GeminiLiveProtocol.classifyClose(code: code, reason: reason)
        case VoiceSocketError.refused:
            return GeminiLiveProtocol.CloseVerdict(final: true, quota: false, message: "Gemini refused the session token.")
        default:
            return GeminiLiveProtocol.CloseVerdict(final: false, quota: false, message: "Gemini closed the call.")
        }
    }

    static func isQuota(_ error: any Error) -> Bool {
        if case Self.closed(let verdict) = error { return verdict.quota }
        return GeminiLiveProtocol.isQuota(error.localizedDescription)
    }
}
