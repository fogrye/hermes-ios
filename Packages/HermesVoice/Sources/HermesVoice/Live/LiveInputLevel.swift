import Foundation

/// The microphone's level for the meter, from the frames a live engine sends: the peak of the frames since the last report,
/// reported at most once per `VoiceTuning.levelReportInterval`.
struct LiveInputLevel {
    private var meter: VoiceLevelMeter?
    private var meterRate = 0
    private var peak: Float = 0
    private var lastReport: ContinuousClock.Instant?

    /// Feeds one frame; returns the level to show when a report is due.
    mutating func add(_ frame: VoiceMicFrame, tuning: VoiceTuning, at instant: ContinuousClock.Instant) -> Float? {
        if meter == nil || meterRate != frame.sampleRate {
            meter = VoiceLevelMeter(sampleRate: frame.sampleRate, tuning: tuning)
            meterRate = frame.sampleRate
        }
        if let reported = meter?.process(pcm: frame.pcm).max() { peak = max(peak, reported) }
        if let lastReport, instant - lastReport < tuning.levelReportInterval { return nil }
        lastReport = instant
        defer { peak = 0 }
        return peak
    }
}
