import Foundation

/// Pure helpers behind `VoiceRecorder`'s "was anything said?" decision. Platform-neutral so they are testable on macOS.
enum AudioLevel {
    /// Average power at or below this reads as 0 (typical room noise floor sits near it).
    static let floorDecibels: Float = -50
    /// Normalised level a recording must exceed at least once to count as speech (≈ -45 dBFS).
    static let silenceThreshold: Float = 0.1
    /// Recordings shorter than this are treated as accidental taps.
    static let minimumDuration: TimeInterval = 0.4

    /// Maps dBFS (`AVAudioRecorder.averagePower`, ≤ 0) to 0…1. Decibels are already logarithmic, so a linear map over
    /// `floorDecibels…0` follows perceived loudness. Non-finite input (−∞ for digital silence, NaN) maps to 0.
    static func normalized(decibels: Float) -> Float {
        guard decibels.isFinite else { return decibels == .infinity ? 1 : 0 }
        let clamped = min(max(decibels, floorDecibels), 0)
        return (clamped - floorDecibels) / -floorDecibels
    }

    static func containsSpeech(duration: TimeInterval, peakLevel: Float) -> Bool {
        duration >= minimumDuration && peakLevel > silenceThreshold
    }
}
