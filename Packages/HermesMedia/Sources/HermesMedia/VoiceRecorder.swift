#if os(iOS)
import AVFoundation
import Foundation
import HermesCore
import Observation

/// Push-to-talk recorder: AAC `.m4a`, mono, 16 kHz, in the temporary directory.
///
/// Auto-stop (5 minutes) and audio-session interruptions end the recording gracefully: `isRecording` turns `false`
/// and the finished file is held until the owner calls `stop()` (which returns it) or `cancel()` (which deletes it).
@MainActor
@Observable
public final class VoiceRecorder: VoiceRecording {
    public static let maximumDuration: TimeInterval = 5 * 60
    public static let mimeType = "audio/mp4"

    public private(set) var isRecording = false
    public private(set) var level: Float = 0
    public private(set) var elapsed: TimeInterval = 0

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var peakLevel: Float = 0
    /// Outcome of a recording that ended by itself (auto-stop / interruption) and awaits `stop()`.
    @ObservationIgnored private var finished: Result<RecordedAudio, DictationError>?

    public init() {}

    /// A recorder released mid-recording (view gone, chat closed) still releases the microphone, the audio session,
    /// the notification observer and the temp file.
    isolated deinit {
        meterTask?.cancel()
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        let hadRecording = recorder != nil
        recorder?.stop()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        if case .success(let audio)? = finished { try? FileManager.default.removeItem(at: audio.url) }
        if hadRecording { deactivateSession() }
    }

    public func start() async throws {
        guard !isRecording else { return }
        discardFinished()
        try await requireMicrophonePermission()
        guard !isRecording else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
        } catch {
            throw DictationError.failed(error.localizedDescription)
        }
        guard session.isInputAvailable else {
            deactivateSession()
            throw DictationError.noMicrophone
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-dictation-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            deactivateSession()
            throw DictationError.failed(error.localizedDescription)
        }
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record() else {
            deactivateSession()
            try? FileManager.default.removeItem(at: url)
            throw DictationError.failed("The microphone could not start recording.")
        }

        self.recorder = recorder
        fileURL = url
        peakLevel = 0
        level = 0
        elapsed = 0
        isRecording = true
        observeInterruptions()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    public func stop() async throws -> RecordedAudio {
        if isRecording {
            return try finalize().get()
        }
        if let finished {
            self.finished = nil
            return try finished.get()
        }
        throw DictationError.failed("Not recording.")
    }

    public func cancel() {
        if isRecording, let recorder {
            recorder.stop()
            let url = fileURL
            teardown()
            if let url { try? FileManager.default.removeItem(at: url) }
        }
        discardFinished()
        elapsed = 0
    }

    // MARK: - Internals

    private func requireMicrophonePermission() async throws {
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

    private func tick() {
        guard let recorder else { return }
        guard recorder.isRecording else {
            // The system stopped the recorder without telling us (e.g. route loss): end gracefully.
            finished = finalize()
            return
        }
        elapsed = recorder.currentTime
        recorder.updateMeters()
        let target = AudioLevel.normalized(decibels: recorder.averagePower(forChannel: 0))
        peakLevel = max(peakLevel, target)
        level = AudioLevel.smoothed(previous: level, target: target)
        if elapsed >= Self.maximumDuration {
            finished = finalize()
        }
    }

    /// Stops the file, tears down the session and judges whether it holds speech.
    private func finalize() -> Result<RecordedAudio, DictationError> {
        guard let recorder, let url = fileURL else { return .failure(.failed("Not recording.")) }
        let duration = recorder.currentTime
        let peak = peakLevel
        recorder.stop()
        elapsed = duration
        teardown()
        guard AudioLevel.containsSpeech(duration: duration, peakLevel: peak) else {
            try? FileManager.default.removeItem(at: url)
            return .failure(.noSpeechDetected)
        }
        return .success(RecordedAudio(url: url, duration: duration, mimeType: Self.mimeType))
    }

    private func teardown() {
        meterTask?.cancel()
        meterTask = nil
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        recorder = nil
        fileURL = nil
        isRecording = false
        level = 0
        deactivateSession()
    }

    private func discardFinished() {
        if case .success(let audio)? = finished {
            try? FileManager.default.removeItem(at: audio.url)
        }
        finished = nil
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let raw, AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.finished = self.finalize()
            }
        }
    }
}
#endif
