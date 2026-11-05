import HermesCore

/// How the composer gets its microphone and speech-to-text engines. The live implementation lives in
/// `LiveComposition`; tests pass fakes.
struct MediaFactory {
    var makeRecorder: () -> any VoiceRecording
    /// Builds the transcriber for `engine`. `profile` scopes the server engine's request.
    var makeTranscriber: (_ engine: DictationEngine, _ dashboard: any DashboardServicing, _ profile: String?) -> any SpeechTranscribing
}
