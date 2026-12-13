#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation

/// State shared with the real-time input tap. Everything here runs on the audio thread: it never touches the main actor.
final class VoiceMicTap: @unchecked Sendable { // every field is read and written under `lock`
    private let lock = NSLock()
    private let target: AVAudioFormat?
    private let sampleRate: Int
    private var continuation: AsyncStream<VoiceMicFrame>.Continuation?
    private var converter: AVAudioConverter?
    private var isMuted = false
    private var isDropping = false
    private var dropUntil: ContinuousClock.Instant?
    private var tail: Duration?

    init(tuning: VoiceTuning) {
        sampleRate = tuning.micSampleRate
        target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(tuning.micSampleRate),
            channels: 1,
            interleaved: false
        )
    }

    func setContinuation(_ new: AsyncStream<VoiceMicFrame>.Continuation?) {
        lock.lock()
        let old = continuation
        continuation = new
        lock.unlock()
        old?.finish()
    }

    func setMuted(_ muted: Bool) {
        lock.lock()
        isMuted = muted
        lock.unlock()
    }

    /// Half duplex: frames are dropped while playing and for `tail` after. `nil` = full duplex, never dropped.
    func setHalfDuplexTail(_ tail: Duration?) {
        lock.lock()
        self.tail = tail
        isDropping = false
        dropUntil = nil
        lock.unlock()
    }

    func setPlaying(_ playing: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let tail else { return }
        isDropping = playing
        dropUntil = playing ? nil : ContinuousClock.now.advanced(by: tail)
    }

    /// Converts one tap buffer to 16 kHz mono s16le and yields it. The buffer is only read, never retained.
    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let continuation, let target, !isMuted, !isDropping else { return }
        if let dropUntil, ContinuousClock.now < dropUntil { return }
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil, output.frameLength > 0,
              let channel = output.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        continuation.yield(VoiceMicFrame(pcm: PCM.s16le(from: samples), sampleRate: sampleRate))
    }
}

/// Measures the player node's output on the audio thread, at most once per `levelReportInterval`.
final class VoiceOutputLevelTap: @unchecked Sendable { // every field is read and written under `lock`
    private let lock = NSLock()
    private let tuning: VoiceTuning
    private var meter: VoiceLevelMeter?
    private var meterRate = 0
    private var lastReport: ContinuousClock.Instant?

    init(tuning: VoiceTuning) {
        self.tuning = tuning
    }

    /// The newest level when one is due, else `nil`.
    func process(_ buffer: AVAudioPCMBuffer) -> Float? {
        guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { return nil }
        let rate = Int(buffer.format.sampleRate)
        guard rate > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if meter == nil || meterRate != rate {
            meter = VoiceLevelMeter(sampleRate: rate, tuning: tuning)
            meterRate = rate
        }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let levels = meter?.process(samples) ?? []
        let now = ContinuousClock.now
        guard let latest = levels.last else { return nil }
        if let lastReport, now - lastReport < tuning.levelReportInterval { return nil }
        lastReport = now
        return latest
    }
}
#endif
