import Foundation
import Testing

@testable import HermesVoice

struct VoiceLevelMeterTests {
    /// ±0.02 maps to byte-domain +2/-3, not the unquantized float RMS.
    private static let expectedLevel = Float(6.5.squareRoot() / 42)

    private static func signal(_ count: Int) -> [Float] {
        (0..<count).map { $0 % 2 == 1 ? -0.02 : 0.02 }
    }

    @Test(arguments: [22050, 44100, 48000, 96000])
    func reportsSixtyTimesPerSecondOnTheByteRMSScale(rate: Int) {
        var meter = VoiceLevelMeter(sampleRate: rate)
        let all = Self.signal(rate)
        var reports = [Float]()
        for start in stride(from: 0, to: rate, by: 128) {
            reports += meter.process(Array(all[start..<min(start + 128, rate)]))
        }
        #expect(reports.count == 60)
        for level in reports {
            #expect(abs(level - Self.expectedLevel) < 1e-6)
        }
    }

    @Test func pcmInputMatchesFloatInput() {
        var meter = VoiceLevelMeter(sampleRate: 16000)
        let reports = meter.process(pcm: PCM.s16le(from: Self.signal(16000)))
        #expect(reports.count == 60)
        #expect(reports.allSatisfy { abs($0 - Self.expectedLevel) < 1e-6 })
    }

    @Test func keepsReportingSilenceWhenTheSignalStops() {
        var meter = VoiceLevelMeter(sampleRate: 48000)
        var reports = meter.process(Self.signal(1024))
        reports += meter.process([Float](repeating: 0, count: 1024))
        #expect(reports.count == 2)
        #expect(abs(reports[0] - Self.expectedLevel) < 1e-6)
        #expect(reports[1] == 0)
    }

    @Test func levelIsCappedAtOne() {
        var meter = VoiceLevelMeter(sampleRate: 6000)
        let loud = (0..<200).map { $0.isMultiple(of: 2) ? Float(1) : Float(-1) }
        #expect(meter.process(loud).allSatisfy { $0 == 1 })
    }

    @Test func decibelLevelsAreOnTheSameScaleAsTheSampleLevel() {
        var meter = VoiceLevelMeter(sampleRate: 16000)
        let amplitude: Float = 0.2
        let signal = (0..<16000).map { $0 % 2 == 1 ? -amplitude : amplitude }
        let sampled = meter.process(signal).last ?? 0
        #expect(abs(sampled - VoiceLevelMeter.level(decibels: 20 * log10(amplitude))) < 0.03)
        #expect(VoiceLevelMeter.level(decibels: -160) < 0.0001)
        #expect(VoiceLevelMeter.level(decibels: 0) == 1)
        #expect(VoiceLevelMeter.level(decibels: 6) == 1)
        #expect(VoiceLevelMeter.level(decibels: .nan) == 0)
        #expect(VoiceLevelMeter.level(decibels: -.infinity) == 0)
    }
}
