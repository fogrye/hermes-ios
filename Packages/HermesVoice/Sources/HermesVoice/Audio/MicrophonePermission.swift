#if os(iOS) || os(watchOS)
import AVFAudio
import HermesCore

/// The one microphone-permission check of the voice engine and of voice-note dictation: granted passes, denied throws, and
/// the first use asks.
public enum MicrophonePermission {
    /// Throws `DictationError.microphonePermissionDenied` unless the app may record.
    public static func require() async throws {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return
        case .denied:
            throw DictationError.microphonePermissionDenied
        case .undetermined:
            guard await AVAudioApplication.requestRecordPermission() else {
                throw DictationError.microphonePermissionDenied
            }
        @unknown default:
            throw DictationError.microphonePermissionDenied
        }
    }
}
#endif
