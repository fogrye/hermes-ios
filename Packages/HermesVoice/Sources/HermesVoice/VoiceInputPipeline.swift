import Foundation

/// What the input pipeline does with microphone frames.
enum VoicePipelineMode: Sendable, Hashable {
    /// Frames are dropped (muted, offline, hold-to-talk not pressed, nothing to hear).
    case off
    /// An utterance is open; silence ends it.
    case capture
    /// An utterance is open and fed; silence never ends it (hold-to-talk).
    case hold
    /// No utterance; the barge-in detector listens for the user talking over the reply.
    case monitor
    /// A barge-in tripped and its utterance is open; the detector ends it after quiet.
    case capturingBarge
}

/// What the pipeline reports to the conversation.
enum VoicePipelineReport: Sendable, Equatable {
    case level(Float)
    case partial(String)
    case utteranceEnded(forced: Bool)
    case idleRestart
    case bargeIn(duringPlayback: Bool)
}

/// Commands are applied in the order they are sent.
enum VoicePipelineCommand: Sendable {
    case mode(VoicePipelineMode, utterance: (any VoiceUtterance)?, preroll: Bool)
    case playing(Bool)
}

/// Consumes microphone frames off the main actor: level meter, endpointer / barge-in detector, the open utterance and a
/// short ring buffer. It reports to the conversation only through `reports`.
actor VoiceInputPipeline {
    nonisolated let reports: AsyncStream<VoicePipelineReport>
    private let reportSink: AsyncStream<VoicePipelineReport>.Continuation
    private let commands: AsyncStream<VoicePipelineCommand>
    private let commandSink: AsyncStream<VoicePipelineCommand>.Continuation

    private let tuning: VoiceTuning
    private let now: VoiceClock
    private var endpointer: VoiceEndpointer
    private var detector: BargeInDetector
    private var meter: VoiceLevelMeter?
    private var meterRate = 0

    private var mode = VoicePipelineMode.off
    private var utterance: (any VoiceUtterance)?
    private var serial = 0
    private var playing = false
    private var tripReported = false
    private var bargeEndPending = false
    private var lastReport: ContinuousClock.Instant?
    private var peakSinceReport: Float = 0
    private var lastPartial = ""

    private var ring: [Data] = []
    private var ringBytes = 0
    private var ringRate = 0

    private var frameTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private var partialTask: Task<Void, Never>?

    init(silenceHold: Duration, tuning: VoiceTuning = .standard, now: @escaping VoiceClock = ContinuousClock.voiceNow) {
        self.tuning = tuning
        self.now = now
        endpointer = VoiceEndpointer(silenceHold: silenceHold, tuning: tuning)
        detector = BargeInDetector(silenceHold: silenceHold, tuning: tuning)
        (reports, reportSink) = AsyncStream.makeStream(of: VoicePipelineReport.self, bufferingPolicy: .unbounded)
        (commands, commandSink) = AsyncStream.makeStream(of: VoicePipelineCommand.self, bufferingPolicy: .unbounded)
    }

    /// Queues a command; commands apply in order.
    nonisolated func send(_ command: VoicePipelineCommand) {
        commandSink.yield(command)
    }

    /// Starts consuming `frames`; a previous stream is dropped.
    func start(frames: AsyncStream<VoiceMicFrame>) {
        frameTask?.cancel()
        frameTask = Task { [weak self] in
            for await frame in frames {
                guard let self else { return }
                await self.process(frame)
            }
        }
        if commandTask == nil {
            let commands = commands
            commandTask = Task { [weak self] in
                for await command in commands {
                    guard let self else { return }
                    await self.apply(command)
                }
            }
        }
    }

    /// The mode currently applied (commands apply asynchronously).
    var currentMode: VoicePipelineMode { mode }

    /// Bytes currently held in the ring buffer.
    var bufferedBytes: Int { ringBytes }

    func stop() {
        frameTask?.cancel()
        commandTask?.cancel()
        partialTask?.cancel()
        frameTask = nil
        commandTask = nil
        partialTask = nil
        mode = .off
        utterance = nil
        commandSink.finish()
        reportSink.finish()
    }

    // MARK: Commands

    private func apply(_ command: VoicePipelineCommand) async {
        switch command {
        case .playing(let value):
            playing = value
        case .mode(let newMode, let newUtterance, let preroll):
            await setMode(newMode, utterance: newUtterance, preroll: preroll)
        }
    }

    private func setMode(_ newMode: VoicePipelineMode, utterance newUtterance: (any VoiceUtterance)?, preroll: Bool) async {
        serial += 1
        let mySerial = serial
        partialTask?.cancel()
        partialTask = nil
        // The conversation parks the pipeline (`.off`) between the trip and the barge capture, so the trip is remembered
        // outside the mode: a detector reset there would need a second trip before it could ever end the utterance.
        let wasTripped = tripReported
        mode = newMode
        utterance = newUtterance
        lastPartial = ""
        let now = now()
        switch newMode {
        case .capture:
            endpointer.reset(at: now)
        case .monitor:
            detector.reset(at: now)
            tripReported = false
            bargeEndPending = false
        case .capturingBarge:
            if !wasTripped { detector.reset(at: now) }
        case .off, .hold:
            break
        }
        if let newUtterance {
            watchPartials(of: newUtterance, serial: mySerial)
            if preroll, case let tail = ringTail(tuning.bargePreroll), !tail.isEmpty {
                await newUtterance.append(tail)
            }
        }
        guard serial == mySerial else { return }
        if newMode == .capturingBarge, bargeEndPending {
            bargeEndPending = false
            finishCapture(.utteranceEnded(forced: false))
        }
    }

    private func watchPartials(of utterance: any VoiceUtterance, serial: Int) {
        partialTask = Task { [weak self] in
            for await text in utterance.partials() {
                guard let self else { return }
                await self.partial(text, serial: serial)
            }
        }
    }

    private func partial(_ text: String, serial partialSerial: Int) {
        guard serial == partialSerial, text != lastPartial else { return }
        lastPartial = text
        if mode == .capture { endpointer.noteRecognizerActivity(at: now()) }
        reportSink.yield(.partial(text))
    }

    // MARK: Frames

    private func process(_ frame: VoiceMicFrame) async {
        let instant = now()
        appendToRing(frame)
        let current = mode
        guard current != .off else { return }
        let startSerial = serial
        if current == .capture || current == .hold || current == .capturingBarge, let utterance {
            await utterance.append(frame.pcm)
        }
        guard serial == startSerial else { return }
        if meter == nil || meterRate != frame.sampleRate {
            meter = VoiceLevelMeter(sampleRate: frame.sampleRate, tuning: tuning)
            meterRate = frame.sampleRate
        }
        guard var activeMeter = meter else { return }
        let levels = activeMeter.process(pcm: frame.pcm)
        meter = activeMeter
        for level in levels {
            peakSinceReport = max(peakSinceReport, level)
            if route(level, at: instant) { break }
        }
        reportLevel(at: instant)
    }

    /// Returns true when the mode ended (stop feeding this frame's remaining levels).
    private func route(_ level: Float, at instant: ContinuousClock.Instant) -> Bool {
        switch mode {
        case .capture:
            switch endpointer.level(level, at: instant) {
            case .utteranceEnded(let forced)?:
                finishCapture(.utteranceEnded(forced: forced))
                return true
            case .idleRestart?:
                finishCapture(.idleRestart)
                return true
            case nil:
                return false
            }
        case .monitor:
            switch detector.level(level, isPlaying: playing, at: instant) {
            case .tripped(let duringPlayback)?:
                if !tripReported {
                    tripReported = true
                    reportSink.yield(.bargeIn(duringPlayback: duringPlayback))
                }
            case .utteranceEnded?:
                if tripReported { bargeEndPending = true }
            case nil:
                break
            }
            return false
        case .capturingBarge:
            if case .utteranceEnded? = detector.level(level, isPlaying: playing, at: instant) {
                finishCapture(.utteranceEnded(forced: false))
                return true
            }
            return false
        case .hold, .off:
            return false
        }
    }

    /// Reports the end of an utterance and stops feeding until the conversation sets the next mode.
    private func finishCapture(_ report: VoicePipelineReport) {
        mode = .off
        utterance = nil
        serial += 1
        partialTask?.cancel()
        partialTask = nil
        reportSink.yield(report)
    }

    private func reportLevel(at instant: ContinuousClock.Instant) {
        guard mode != .off else { return }
        if let lastReport, instant - lastReport < tuning.levelReportInterval { return }
        lastReport = instant
        reportSink.yield(.level(peakSinceReport))
        peakSinceReport = 0
    }

    // MARK: Ring buffer

    private func appendToRing(_ frame: VoiceMicFrame) {
        guard !frame.pcm.isEmpty else { return }
        ringRate = frame.sampleRate
        ring.append(frame.pcm)
        ringBytes += frame.pcm.count
        let cap = ringByteCount(tuning.ringBuffer)
        while ring.count > 1, ringBytes - ring[0].count >= cap {
            ringBytes -= ring.removeFirst().count
        }
    }

    private func ringByteCount(_ duration: Duration) -> Int {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return Int((seconds * Double(ringRate)).rounded()) * 2
    }

    /// The most recent audio, at most `duration` long.
    private func ringTail(_ duration: Duration) -> Data {
        let wanted = ringByteCount(duration)
        guard wanted > 0 else { return Data() }
        var chunks: [Data] = []
        var total = 0
        for chunk in ring.reversed() {
            chunks.append(chunk)
            total += chunk.count
            if total >= wanted { break }
        }
        var data = Data(capacity: total)
        for chunk in chunks.reversed() { data.append(chunk) }
        if data.count > wanted { data = Data(data.suffix(wanted)) }
        return data
    }
}
