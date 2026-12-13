import Foundation
import Testing

@testable import HermesVoice

struct VoiceTonesTests {
    private let tuning = VoiceTuning.standard

    private func peak(_ data: Data) -> Float {
        PCM.floats(fromS16LE: data).map { abs($0) }.max() ?? 0
    }

    @Test(arguments: [
        (VoiceEarcon.listening, 1920),
        (VoiceEarcon.ended, 2880),
        (VoiceEarcon.error, 3600),
        (VoiceEarcon.attention, 5280),
    ])
    func earconsHaveTheirDuration(kind: VoiceEarcon, samples: Int) {
        let data = VoiceTones.earcon(kind)
        #expect(data.count == samples * 2)
    }

    @Test(arguments: [VoiceEarcon.listening, .ended, .attention, .error])
    func earconsStayAtTheirGain(kind: VoiceEarcon) {
        let level = peak(VoiceTones.earcon(kind))
        #expect(level > 0.04)
        #expect(level <= tuning.earconGain + 0.001)
    }

    @Test func attentionIsTwoBeepsWithASilentGap() {
        let samples = PCM.floats(fromS16LE: VoiceTones.earcon(.attention))
        let beep = 1920
        let gap = 1440
        #expect(samples[beep..<(beep + gap)].allSatisfy { $0 == 0 })
        #expect(samples[0..<beep].contains { abs($0) > 0.04 })
        #expect(samples[(beep + gap)...].contains { abs($0) > 0.04 })
    }

    @Test func thinkingBlipLastsOneSixtyMillisecondsAndStaysQuiet() {
        let data = VoiceTones.thinkingBlip(index: 0)
        #expect(data.count == 3840 * 2)
        let level = peak(data)
        #expect(level > 0.03)
        #expect(level <= tuning.thinkingBlipPeakGain + 0.001)
        #expect(abs(PCM.floats(fromS16LE: data)[0]) < 0.001)
    }

    @Test func blipPitchAlternatesByIndex() {
        let high = VoiceTones.thinkingBlip(index: 0)
        let low = VoiceTones.thinkingBlip(index: 1)
        #expect(high != low)
        #expect(VoiceTones.thinkingBlip(index: 2) == high)
        #expect(VoiceTones.thinkingBlip(index: 3) == low)
    }

    @Test func firstDelayThenUniformInterval() {
        #expect(VoiceTones.thinkingDelay(index: 0, random: 0.9) == .milliseconds(400))
        #expect(VoiceTones.thinkingDelay(index: 1, random: 0) == .milliseconds(800))
        #expect(VoiceTones.thinkingDelay(index: 5, random: 0.5) == .milliseconds(1000))
        #expect(VoiceTones.thinkingDelay(index: 2, random: 0.999) < .milliseconds(1200))
    }

    @Test func repeatsWhileActive() {
        // Slowest cadence still yields several blips in five seconds (Desktop: at least 3).
        var elapsed = Duration.zero
        var blips = 0
        for index in 0..<20 {
            elapsed += VoiceTones.thinkingDelay(index: index, random: 1)
            if elapsed <= .seconds(5) { blips += 1 }
        }
        #expect(blips >= 3)
    }

    @Test func oneLoopYieldsAtMostTwoBlipsInThirteenHundredMilliseconds() {
        // Desktop: "start is idempotent — at most ~2 blips in 1.3 s (first at 400 ms, next ≥ 800 ms later)".
        var elapsed = Duration.zero
        var blips = 0
        for index in 0..<10 {
            elapsed += VoiceTones.thinkingDelay(index: index, random: 0)
            if elapsed <= .milliseconds(1300) { blips += 1 }
        }
        #expect(blips <= 2)
    }
}
