#if os(iOS)
import AVFoundation
import Foundation
import HermesCore
import HermesVoice

/// What the recorder core tells the main-actor `VoiceRecorder`: a snapshot behind one coalesced wake-up (`CoalescedState`).
struct DictationSnapshot: Sendable {
    /// The microphone level on the meter's scale (`VoiceLevelMeter.level(decibels:)`).
    var level: Float = 0
    /// Seconds recorded so far.
    var elapsed: TimeInterval = 0
    /// The recording ended by itself (time limit, interruption, route loss) and its file awaits `stop()`.
    var endedByItself = false
}

/// What the main-actor `VoiceRecorder` sends to its `DictationRecorderCore`: applied in order, off the main thread.
enum DictationCommand: Sendable {
    case start(CheckedContinuation<Void, any Error>)
    case stop(CheckedContinuation<Result<RecordedAudio, DictationError>, Never>)
    case cancel
}

/// Everything that talks to `AVAudioSession` and `AVAudioRecorder` for `VoiceRecorder`, on a serial queue of its own (the
/// pattern of `VoiceAudioCore`): activating the session, preparing and starting the recorder, reading the meter 20 times a
/// second and finishing the file all block for milliseconds to hundreds of milliseconds; none of it may run on the main actor.
///
/// Commands arrive in order from the recorder (`run`); the level and the end of a recording that stopped by itself go back
/// through the snapshot.
actor DictationRecorderCore {
    nonisolated private let queue = DispatchSerialQueue(label: "xyz.kuvshynov.hermes.dictation-recorder", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// How often the meter is read.
    static let meterInterval: Duration = .milliseconds(50)

    private let hub: CoalescedState<DictationSnapshot>
    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var meterTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var peakLevel: Float = 0
    /// Outcome of a recording that ended by itself and awaits `stop()`.
    private var finished: Result<RecordedAudio, DictationError>?

    init(hub: CoalescedState<DictationSnapshot>) {
        self.hub = hub
    }

    /// Applies the recorder's commands until the stream ends (the recorder was released): then nothing is left recording.
    func run(_ commands: AsyncStream<DictationCommand>) async {
        for await command in commands {
            switch command {
            case .start(let reply):
                do {
                    try await start()
                    reply.resume()
                } catch {
                    reply.resume(throwing: error)
                }
            case .stop(let reply):
                reply.resume(returning: stop())
            case .cancel:
                cancel()
            }
        }
        cancel()
    }

    // MARK: Commands

    private func start() async throws {
        guard recorder == nil else { return }
        discardFinished()
        try await MicrophonePermission.require()
        guard recorder == nil else { return }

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
        hub.update { $0 = DictationSnapshot() }
        observeInterruptions()
        meterTask = Task { [weak self] in await self?.meterLoop() }
    }

    /// Finishes the file and returns it, or the file of a recording that already ended by itself.
    private func stop() -> Result<RecordedAudio, DictationError> {
        if recorder != nil { return finalize() }
        if let finished {
            self.finished = nil
            return finished
        }
        return .failure(.failed("Not recording."))
    }

    private func cancel() {
        if let recorder {
            recorder.stop()
            let url = fileURL
            teardown()
            if let url { try? FileManager.default.removeItem(at: url) }
        }
        discardFinished()
        hub.update { $0 = DictationSnapshot() }
    }

    // MARK: Metering

    /// Reads the meter every `meterInterval` until the recording ends (its teardown cancels this).
    private func meterLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.meterInterval)
            guard !Task.isCancelled else { return }
            tick()
        }
    }

    private func tick() {
        guard let recorder else { return }
        guard recorder.isRecording else {
            // The system stopped the recorder without telling us (e.g. route loss): end gracefully.
            endByItself()
            return
        }
        let elapsed = recorder.currentTime
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        peakLevel = max(peakLevel, AudioLevel.normalized(decibels: power))
        let level = VoiceLevelMeter.level(decibels: power)
        hub.update {
            $0.level = level
            $0.elapsed = elapsed
        }
        if elapsed >= VoiceRecorder.maximumDuration { endByItself() }
    }

    private func endByItself() {
        finished = finalize()
        hub.update {
            $0.level = 0
            $0.endedByItself = true
        }
    }

    // MARK: Internals

    /// Stops the file, tears down the session and judges whether it holds speech.
    private func finalize() -> Result<RecordedAudio, DictationError> {
        guard let recorder, let url = fileURL else { return .failure(.failed("Not recording.")) }
        let duration = recorder.currentTime
        let peak = peakLevel
        recorder.stop()
        teardown()
        guard AudioLevel.containsSpeech(duration: duration, peakLevel: peak) else {
            try? FileManager.default.removeItem(at: url)
            return .failure(.noSpeechDetected)
        }
        return .success(RecordedAudio(url: url, duration: duration, mimeType: VoiceRecorder.mimeType))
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
            queue: nil
        ) { [weak self] notification in
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let raw, AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { await self?.interrupted() }
        }
    }

    private func interrupted() {
        guard recorder != nil else { return }
        endByItself()
    }
}
#endif
