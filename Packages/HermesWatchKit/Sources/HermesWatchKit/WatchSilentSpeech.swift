import Foundation
import HermesVoice

/// The reply's voice when Spoken replies is off: nothing is played, the reply is read on the screen. A reply is "spoken" the
/// moment its text is complete, so the conversation goes back to listening right after it.
struct SilentSpeech: VoiceSpeaking {
    func prepare() async {}

    func begin() async -> any VoiceSpeechSession {
        SilentSpeechSession()
    }
}

final class SilentSpeechSession: VoiceSpeechSession {
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let continuation: AsyncStream<VoiceSpeechEvent>.Continuation

    init() {
        (stream, continuation) = AsyncStream<VoiceSpeechEvent>.makeStream()
    }

    func output() -> AsyncStream<VoiceSpeechEvent> { stream }

    func append(_ text: String) async {}

    func finish() async {
        continuation.yield(.finished)
        continuation.finish()
    }

    func stop() async {
        continuation.finish()
    }
}
