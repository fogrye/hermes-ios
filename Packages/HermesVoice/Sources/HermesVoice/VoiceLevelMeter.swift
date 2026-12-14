import Foundation

/// Port of Desktop's `voice-level-processor.ts`: a rolling RMS window over byte-scaled samples, reported
/// `levelReportsPerSecond` times per second of audio.
public struct VoiceLevelMeter: Sendable {
    private let tuning: VoiceTuning
    private let reportInterval: Double
    private var window: [Float]
    private var cursor = 0
    private var received = 0
    private var nextReport: Double

    public init(sampleRate: Int, tuning: VoiceTuning = .standard) {
        self.tuning = tuning
        reportInterval = Double(sampleRate) / Double(tuning.levelReportsPerSecond)
        window = [Float](repeating: 0, count: tuning.levelWindowSamples)
        nextReport = reportInterval
    }

    /// Feeds Float samples (-1…1); returns the levels (0…1) reported during this chunk, oldest first.
    public mutating func process(_ samples: [Float]) -> [Float] {
        var reports = [Float]()
        for sample in samples {
            window[cursor] = sample
            cursor = (cursor + 1) % window.count
            received += 1
            if Double(received) >= nextReport {
                nextReport += reportInterval
                reports.append(currentLevel())
            }
        }
        return reports
    }

    /// Same for s16le mono PCM.
    public mutating func process(pcm: Data) -> [Float] {
        process(PCM.floats(fromS16LE: pcm))
    }

    /// The meter level (0…1) of an average power in dBFS, as `AVAudioRecorder.averagePower` reports it, on the scale `process`
    /// reports (the RMS of the byte-scaled samples over `levelDivisor`), so every meter in the app reads alike.
    public static func level(decibels: Float, tuning: VoiceTuning = .standard) -> Float {
        guard decibels.isFinite else { return decibels == .infinity ? 1 : 0 }
        let amplitude = Float(pow(10.0, Double(min(decibels, 0)) / 20))
        return min(1, amplitude * 128 / tuning.levelDivisor)
    }

    private func currentLevel() -> Float {
        var sum: Float = 0
        for sample in window {
            // Preserves AnalyserNode.getByteTimeDomainData's scale and the existing thresholds.
            let centered = max(0, min(255, (128 * (sample + 1)).rounded(.down))) - 128
            sum += centered * centered
        }
        return min(1, (sum / Float(window.count)).squareRoot() / tuning.levelDivisor)
    }
}
