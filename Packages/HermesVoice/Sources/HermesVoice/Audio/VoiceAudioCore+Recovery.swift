#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation
import HermesCore
import OSLog

let voiceAudioLogger = Logger(subsystem: "xyz.kuvshynov.hermes", category: "VoiceAudio")

/// The input node reported no usable hardware format; retried once after the session policy is re-applied.
struct VoiceAudioInputFormatUnavailable: Error, Equatable {}

/// An `AVAudioEngine` snapshots its I/O formats when first touched; route and session changes make a kept engine stale.
/// Every rendering lifetime therefore starts on a new engine, and one graph/format failure is retried after the session is
/// re-applied (see Conduit `VoiceAudioEngineRecovery`).
enum VoiceAudioEngineRecovery {
    /// kAudioUnitErr_FormatNotSupported.
    static let formatNotSupported = -10868
    /// kAudioUnitErr_FailedInitialization.
    static let failedInitialization = -10875
    /// kAudioUnitErr_CannotDoInCurrentContext.
    static let cannotDoInCurrentContext = -10863

    private static let coreAudioDomains: Set<String> = ["com.apple.coreaudio.avfaudio", NSOSStatusErrorDomain]
    private static let recoverableCodes: Set<Int> = [formatNotSupported, failedInitialization, cannotDoInCurrentContext]

    static func isRecoverable(_ error: Error) -> Bool {
        if error is VoiceAudioInputFormatUnavailable { return true }
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 8 {
            if coreAudioDomains.contains(nsError.domain), recoverableCodes.contains(nsError.code) { return true }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// The explicit tap format when the node's output rate disagrees with the hardware (a nil-format tap would raise).
    static func tapFormat(nodeOutput: AVAudioFormat, hardware: AVAudioFormat) -> AVAudioFormat? {
        guard nodeOutput.sampleRate > 0, abs(nodeOutput.sampleRate - hardware.sampleRate) >= 0.5 else { return nil }
        return hardware
    }

    /// Rebuilds and starts; on a recoverable failure re-applies the session and retries once; on a second failure
    /// `switchMicrophone` (Bluetooth input → built-in microphone) gets one more attempt.
    /// Runs on the audio core's queue (every closure is isolated to it).
    static func startFresh(
        rebuild: () -> Void,
        reassert: () throws -> Void,
        start: () throws -> Void,
        switchMicrophone: (() throws -> Bool)?
    ) throws {
        rebuild()
        do {
            try start()
        } catch where isRecoverable(error) {
            try reassert()
            rebuild()
            do {
                try start()
            } catch let graphError where isRecoverable(graphError) {
                guard let switchMicrophone else { throw graphError }
                let switched: Bool
                do {
                    switched = try switchMicrophone()
                } catch {
                    throw graphError
                }
                guard switched else { throw graphError }
                rebuild()
                try start()
            }
        }
    }
}

extension VoiceAudioCore {
    /// Conversation: `.playAndRecord` / `.voiceChat`; Read aloud: `.playback` / `.spokenAudio` ducking other audio.
    func applySession() throws {
        let session = AVAudioSession.sharedInstance()
        if playbackOnly {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        } else {
            #if os(iOS)
            let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .defaultToSpeaker]
            #else
            let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
            #endif
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
        }
        try session.setActive(true)
    }

    func releaseSession() {
        #if os(iOS)
        if forcedBuiltInMicrophone {
            try? AVAudioSession.sharedInstance().setPreferredInput(nil)
            forcedBuiltInMicrophone = false
        }
        #endif
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Starts a fresh engine through the recovery ladder.
    func startEngine() throws {
        let fallback: (() throws -> Bool)? = playbackOnly ? nil : { [self] in try engageBuiltInMicrophone() }
        try VoiceAudioEngineRecovery.startFresh(
            rebuild: { tearDownEngine() },
            reassert: { try applySession() },
            start: { try buildAndStartEngine() },
            switchMicrophone: fallback
        )
    }

    /// When the input is a Bluetooth headset that won't start, records from the built-in microphone instead.
    private func engageBuiltInMicrophone() throws -> Bool {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let bluetooth: Set<AVAudioSession.Port> = [.bluetoothHFP, .bluetoothLE]
        guard session.currentRoute.inputs.contains(where: { bluetooth.contains($0.portType) }),
              let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return false }
        try session.setPreferredInput(builtIn)
        forcedBuiltInMicrophone = true
        voiceAudioLogger.notice("Headset microphone failed to start; using the built-in microphone")
        return true
        #else
        return false
        #endif
    }

    static func requireMicrophonePermission() async throws {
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

    static func dictationError(_ error: Error) -> DictationError {
        if let dictation = error as? DictationError { return dictation }
        if error is VoiceAudioInputFormatUnavailable { return .noMicrophone }
        return .failed(error.localizedDescription)
    }
}
#endif
