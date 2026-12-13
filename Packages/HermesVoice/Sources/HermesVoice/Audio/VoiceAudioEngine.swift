#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation
import HermesCore

/// Full-duplex voice audio: echo-cancelled microphone capture (16 kHz s16le frames) and queued PCM playback on one engine.
/// `VoiceAudioEngine(playbackOnly: true)` is the Read aloud configuration: no input node, no voice processing.
@MainActor
public final class VoiceAudioEngine: VoiceAudio {
    /// Set by the owner; the engine writes the output level here (≤ 20 Hz).
    public var levels: VoiceLevels?

    let playbackOnly: Bool
    let tuning: VoiceTuning
    var duplex: VoiceDuplex = .full
    var engine: AVAudioEngine?
    var player: AVAudioPlayerNode?
    var outputRate: Double
    let mic: VoiceMicTap
    var isRunning = false
    var isInterrupted = false
    var isInputMuted = false
    var forcedBuiltInMicrophone = false
    var eventContinuation: AsyncStream<VoiceAudioEvent>.Continuation?
    var sessionObservers: [NSObjectProtocol] = []
    var configurationObserver: NSObjectProtocol?
    var pendingRebuild: Task<Void, Never>?

    // Playback state (see +Playback).
    var queue: [QueuedBuffer] = []
    var nextBufferID = 0
    var generation = 0
    var scheduledEnd = ContinuousClock.now
    var drainWaiters: [CheckedContinuation<Void, Never>] = []
    var drainWatchdog: Task<Void, Never>?
    var byteCarry = PCMByteCarry()

    struct QueuedBuffer {
        let id: Int
        let buffer: AVAudioPCMBuffer
    }

    public init(playbackOnly: Bool = false, tuning: VoiceTuning = .standard) {
        self.playbackOnly = playbackOnly
        self.tuning = tuning
        outputRate = tuning.defaultSpeechSampleRate
        mic = VoiceMicTap(tuning: tuning)
    }

    // MARK: VoiceAudio

    public var isPlaying: Bool { !queue.isEmpty }

    public func start(duplex: VoiceDuplex) async throws {
        guard !isRunning else { return }
        do {
            if !playbackOnly { try await Self.requireMicrophonePermission() }
            self.duplex = duplex
            if case let .half(tail) = duplex { mic.setHalfDuplexTail(tail) } else { mic.setHalfDuplexTail(nil) }
            try applySession()
            try startEngine()
        } catch {
            tearDownEngine()
            releaseSession()
            throw Self.dictationError(error)
        }
        isRunning = true
        isInterrupted = false
        observeSession()
    }

    public func stop() {
        pendingRebuild?.cancel()
        pendingRebuild = nil
        for token in sessionObservers { NotificationCenter.default.removeObserver(token) }
        sessionObservers.removeAll()
        let wasRunning = isRunning
        isRunning = false
        clearQueue()
        tearDownEngine()
        mic.setContinuation(nil)
        eventContinuation?.finish()
        eventContinuation = nil
        levels?.output = 0
        if wasRunning { releaseSession() }
    }

    public func microphone() -> AsyncStream<VoiceMicFrame> {
        let (stream, continuation) = AsyncStream<VoiceMicFrame>.makeStream(bufferingPolicy: .bufferingNewest(256))
        mic.setContinuation(continuation)
        return stream
    }

    public func events() -> AsyncStream<VoiceAudioEvent> {
        let (stream, continuation) = AsyncStream<VoiceAudioEvent>.makeStream()
        eventContinuation?.finish()
        eventContinuation = continuation
        return stream
    }

    public func setInputMuted(_ muted: Bool) {
        isInputMuted = muted
        mic.setMuted(muted)
        applyVoiceProcessingMute()
    }

    /// Re-applies the session and rebuilds the engine (after an interruption or a failure).
    public func resume() throws {
        guard isRunning else { throw DictationError.failed("Audio isn't running.") }
        do {
            try applySession()
            try startEngine()
        } catch {
            throw Self.dictationError(error)
        }
        isInterrupted = false
    }

    // MARK: Engine

    func emit(_ event: VoiceAudioEvent) {
        eventContinuation?.yield(event)
    }

    func applyVoiceProcessingMute() {
        guard !playbackOnly, case .full = duplex, let engine else { return }
        engine.inputNode.isVoiceProcessingInputMuted = isInputMuted
    }

    /// One rendering lifetime: a new engine, with voice processing first (it swaps both I/O nodes), the player, the taps.
    func buildAndStartEngine() throws {
        let engine = AVAudioEngine()
        do {
            if !playbackOnly, case .full = duplex {
                try engine.inputNode.setVoiceProcessingEnabled(true)
            }
            let player = AVAudioPlayerNode()
            engine.attach(player)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1) else {
                throw DictationError.failed("Unsupported audio format.")
            }
            engine.connect(player, to: engine.mainMixerNode, format: format)
            if !playbackOnly { try installMicrophoneTap(on: engine) }
            installOutputTap(on: player)
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.player = player
            observeConfiguration(of: engine)
            applyVoiceProcessingMute()
        } catch {
            if !playbackOnly { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
            throw error
        }
    }

    private func installMicrophoneTap(on engine: AVAudioEngine) throws {
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw VoiceAudioInputFormatUnavailable() }
        let format = VoiceAudioEngineRecovery.tapFormat(nodeOutput: input.outputFormat(forBus: 0), hardware: hardware)
        let tap = mic
        // Runs on the audio thread: @Sendable keeps the closure off the main actor.
        input.installTap(onBus: 0, bufferSize: tuning.tapBufferSize, format: format) { @Sendable buffer, _ in
            tap.process(buffer)
        }
    }

    func installOutputTap(on player: AVAudioPlayerNode) {
        let meter = VoiceOutputLevelTap(tuning: tuning)
        player.installTap(onBus: 0, bufferSize: tuning.tapBufferSize, format: nil) { @Sendable [weak self] buffer, _ in
            guard let level = meter.process(buffer) else { return }
            Task { @MainActor [weak self] in self?.levels?.output = level }
        }
    }

    func tearDownEngine() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        player?.removeTap(onBus: 0)
        player?.stop()
        if let engine {
            if !playbackOnly { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
        }
        player = nil
        engine = nil
    }

    // MARK: Notifications

    private func observeConfiguration(of engine: AVAudioEngine) {
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleRebuild(resetSession: false) }
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in self?.handleInterruption(typeRaw: raw) }
        })
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard raw != AVAudioSession.RouteChangeReason.categoryChange.rawValue else { return }
            Task { @MainActor [weak self] in self?.scheduleRebuild(resetSession: false) }
        })
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleRebuild(resetSession: true) }
        })
    }

    private func handleInterruption(typeRaw: UInt?) {
        guard isRunning, let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            isInterrupted = true
            pendingRebuild?.cancel()
            pendingRebuild = nil
            clearQueue()
            tearDownEngine()
            emit(.interruptionBegan)
        case .ended:
            emit(.interruptionEnded)
        @unknown default:
            break
        }
    }

    private func scheduleRebuild(resetSession: Bool) {
        guard isRunning, !isInterrupted, pendingRebuild == nil else { return }
        let debounce = tuning.rebuildDebounce
        pendingRebuild = Task { [weak self] in
            try? await ContinuousClock().sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            self.pendingRebuild = nil
            self.rebuildAfterChange(resetSession: resetSession)
        }
    }

    private func rebuildAfterChange(resetSession: Bool) {
        guard isRunning, !isInterrupted else { return }
        do {
            if resetSession { try applySession() }
            try rebuildEngine()
            emit(.engineRestarted)
        } catch {
            emit(.failed(Self.dictationErrorMessage(error)))
        }
    }

    static func dictationErrorMessage(_ error: Error) -> String {
        switch dictationError(error) {
        case let .failed(message), let .transcriptionUnavailable(message): message
        case .microphonePermissionDenied: "Microphone access is denied."
        case .noMicrophone: "No microphone is available."
        case .noSpeechDetected: "No speech detected."
        }
    }
}
#endif
