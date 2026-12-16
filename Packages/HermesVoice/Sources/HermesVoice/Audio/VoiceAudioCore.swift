#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation
import HermesCore

/// Everything that talks to `AVAudioSession` and `AVAudioEngine` for `VoiceAudioEngine`, on a serial queue of its own.
/// Activating the session, enabling voice processing, building, starting and tearing down an engine, converting and
/// scheduling PCM all block for tens to hundreds of milliseconds; none of it may run on the main actor.
///
/// Commands arrive in order from the engine (`run`); results go back through `VoiceAudioHub`.
actor VoiceAudioCore {
    nonisolated private let queue = DispatchSerialQueue(label: "xyz.kuvshynov.hermes.voice-audio", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    let playbackOnly: Bool
    let tuning: VoiceTuning
    let hub: VoiceAudioHub
    let mic: VoiceMicTap

    var duplex: VoiceDuplex = .full
    var engine: AVAudioEngine?
    var player: AVAudioPlayerNode?
    /// The input hardware format the running engine was built against (a configuration change that leaves it as it is
    /// asks for nothing).
    var builtInputFormat: AVAudioFormat?
    var outputRate: Double
    var isRunning = false
    var isInterrupted = false
    var isInputMuted = false
    /// Playback volume 0…1, kept across engine rebuilds.
    var outputVolume: Float = 1
    var forcedBuiltInMicrophone = false
    var sessionObservers: [NSObjectProtocol] = []
    var configurationObserver: NSObjectProtocol?
    var pendingRebuild: Task<Void, Never>?

    // Playback (see +Playback).
    var buffers: [QueuedBuffer] = []
    var nextBufferID = 0
    /// Bumped whenever the queue is dropped; completions of earlier buffers are ignored.
    var epoch = 0
    /// The engine's playback generation of the newest command (see `VoiceAudioEngine`).
    var commandGeneration = 0
    var processedSeq = -1
    var scheduledEnd = ContinuousClock.now
    var drainWatchdog: Task<Void, Never>?
    var byteCarry = PCMByteCarry()

    struct QueuedBuffer {
        let id: Int
        let buffer: AVAudioPCMBuffer
    }

    init(playbackOnly: Bool, tuning: VoiceTuning, hub: VoiceAudioHub, mic: VoiceMicTap) {
        self.playbackOnly = playbackOnly
        self.tuning = tuning
        self.hub = hub
        self.mic = mic
        outputRate = tuning.defaultSpeechSampleRate
    }

    /// Applies the engine's commands until the stream ends.
    func run(_ commands: AsyncStream<VoiceAudioCommand>) async {
        for await command in commands {
            switch command {
            case .start(let duplex, let reply):
                do {
                    try await start(duplex: duplex)
                    reply.resume()
                } catch {
                    reply.resume(throwing: error)
                }
            case .resume(let reply):
                do {
                    try resume()
                    reply.resume()
                } catch {
                    reply.resume(throwing: error)
                }
            case .stop:
                stop()
            case .play(let pcm, let rate, let generation, let seq):
                play(pcm, sampleRate: rate, generation: generation, seq: seq)
            case .stopPlayback(let generation):
                stopPlayback(generation: generation)
            case .setInputMuted(let muted):
                isInputMuted = muted
                applyVoiceProcessingMute()
            case .setOutputVolume(let volume):
                outputVolume = volume
                player?.volume = volume
            }
        }
        stop()
    }

    // MARK: Lifecycle

    private func start(duplex: VoiceDuplex) async throws {
        guard !isRunning else { return }
        do {
            if !playbackOnly { try await MicrophonePermission.require() }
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

    private func stop() {
        pendingRebuild?.cancel()
        pendingRebuild = nil
        for token in sessionObservers { NotificationCenter.default.removeObserver(token) }
        sessionObservers.removeAll()
        let wasRunning = isRunning
        isRunning = false
        clearQueue()
        tearDownEngine()
        playbackEnded()
        if wasRunning { releaseSession() }
    }

    /// Re-applies the session and rebuilds the engine (after an interruption or a failure).
    private func resume() throws {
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
            player.volume = outputVolume
            engine.attach(player)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1) else {
                throw DictationError.failed("Unsupported audio format.")
            }
            engine.connect(player, to: engine.mainMixerNode, format: format)
            if !playbackOnly { builtInputFormat = try installMicrophoneTap(on: engine) }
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

    private func installMicrophoneTap(on engine: AVAudioEngine) throws -> AVAudioFormat {
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw VoiceAudioInputFormatUnavailable() }
        let format = VoiceAudioEngineRecovery.tapFormat(nodeOutput: input.outputFormat(forBus: 0), hardware: hardware)
        let tap = mic
        // Runs on the audio thread: @Sendable keeps the closure off any actor.
        input.installTap(onBus: 0, bufferSize: tuning.tapBufferSize, format: format) { @Sendable buffer, _ in
            tap.process(buffer)
        }
        return hardware
    }

    func installOutputTap(on player: AVAudioPlayerNode) {
        let meter = VoiceOutputLevelTap(tuning: tuning)
        let hub = hub
        player.installTap(onBus: 0, bufferSize: tuning.tapBufferSize, format: nil) { @Sendable buffer, _ in
            guard let level = meter.process(buffer) else { return }
            hub.publishLevel(level)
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
        builtInputFormat = nil
    }

    // MARK: Notifications

    private func observeConfiguration(of engine: AVAudioEngine) {
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.configurationChanged() }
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
            Task { await self?.handleInterruption(typeRaw: raw) }
        })
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            voiceAudioLogger.debug("route change, reason \(raw ?? 0)")
            guard raw != AVAudioSession.RouteChangeReason.categoryChange.rawValue else { return }
            Task { await self?.scheduleRebuild(resetSession: false) }
        })
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.scheduleRebuild(resetSession: true) }
        })
    }

    /// The engine stopped itself (or says so): rebuild. A notification the running engine did not need (it still runs and
    /// its input hardware is what it was built against) is ignored, or the rebuild's own start would ask for the next one.
    private func configurationChanged() {
        let running = engine?.isRunning ?? false
        voiceAudioLogger.debug("engine configuration change; engine running: \(running)")
        if let engine, engine.isRunning, !playbackOnly, let built = builtInputFormat,
           engine.inputNode.inputFormat(forBus: 0) == built {
            return
        }
        scheduleRebuild(resetSession: false)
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
            playbackEnded()
            hub.emit(.interruptionBegan)
        case .ended:
            hub.emit(.interruptionEnded)
        @unknown default:
            break
        }
    }

    private func scheduleRebuild(resetSession: Bool) {
        guard isRunning, !isInterrupted, pendingRebuild == nil else { return }
        let debounce = tuning.rebuildDebounce
        pendingRebuild = Task { [weak self] in
            await self?.rebuild(after: debounce, resetSession: resetSession)
        }
    }

    private func rebuild(after debounce: Duration, resetSession: Bool) async {
        try? await ContinuousClock().sleep(for: debounce)
        guard !Task.isCancelled else { return }
        pendingRebuild = nil
        rebuildAfterChange(resetSession: resetSession)
    }

    private func rebuildAfterChange(resetSession: Bool) {
        guard isRunning, !isInterrupted else { return }
        do {
            if resetSession { try applySession() }
            try rebuildEngine()
            hub.emit(.engineRestarted)
        } catch {
            hub.emit(.failed(Self.dictationErrorMessage(error)))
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
