import HermesVoice

/// Simulator tests of the voice loop (the iPhone app's `HERMES_UITEST_VOICE`): the Watch app's debug build sets these to a
/// scripted microphone and recognizer. `nil` in normal use: the real audio engine and the server's recognition.
@MainActor
public enum WatchVoiceTestHooks {
    public static var makeAudio: (() -> any VoiceAudio)?
    public static var makeRecognizer: (() -> any VoiceRecognizing)?
}
