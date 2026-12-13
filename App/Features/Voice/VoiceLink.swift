import Foundation

/// The voice links: `hermes://voice-session` (a tap on the voice Live Activity: the chat is already in front) and
/// `hermes://voice` (start a voice chat in a new chat).
enum VoiceLink: Equatable {
    case session
    case start

    static func parse(_ url: URL) -> Self? {
        guard url.scheme == LiveActivityShared.urlScheme else { return nil }
        switch url.host {
        case "voice-session": return .session
        case "voice": return .start
        default: return nil
        }
    }
}
