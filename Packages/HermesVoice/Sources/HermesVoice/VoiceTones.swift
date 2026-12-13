import Foundation

public enum VoiceEarcon: Sendable, Hashable { case listening, ended, attention, error }

/// Synthesised sounds: the thinking blip of Desktop's `thinking-sound.ts` and the conversation earcons, rendered as
/// s16le mono at `tuning.tonesSampleRate`.
public enum VoiceTones {
    public static func earcon(_ kind: VoiceEarcon, tuning: VoiceTuning = .standard) -> Data {
        let rate = tuning.tonesSampleRate
        let gain = tuning.earconGain
        switch kind {
        case .listening:
            return tone(tuning.listeningEarconHz, tuning.listeningEarconDuration, gain, rate)
        case .ended:
            return tone(tuning.endedEarconHz, tuning.endedEarconDuration, gain, rate)
        case .error:
            return tone(tuning.errorEarconHz, tuning.errorEarconDuration, gain, rate)
        case .attention:
            let beep = tone(tuning.attentionEarconHz, tuning.attentionEarconDuration, gain, rate)
            let gap = Data(count: sampleCount(tuning.attentionEarconGap, rate) * 2)
            return beep + gap + beep
        }
    }

    /// One soft "blub": a sine gliding `f → glide·f` with exponential attack and decay. Pitch alternates by index.
    public static func thinkingBlip(index: Int, tuning: VoiceTuning = .standard) -> Data {
        let rate = Double(tuning.tonesSampleRate)
        let duration = seconds(tuning.thinkingBlipDuration)
        let attack = seconds(tuning.thinkingBlipAttack)
        let pitch = index.isMultiple(of: 2) ? tuning.thinkingPitchHigh : tuning.thinkingPitchLow
        let glide = tuning.thinkingBlipGlide
        let floorGain = Double(tuning.thinkingBlipFloorGain)
        let peakGain = Double(tuning.thinkingBlipPeakGain)
        let count = sampleCount(tuning.thinkingBlipDuration, tuning.tonesSampleRate)
        var samples = [Float]()
        samples.reserveCapacity(count)
        for sample in 0..<count {
            let time = Double(sample) / rate
            // Phase of an exponential frequency ramp pitch → pitch·glide over the blip.
            let phase = 2 * Double.pi * pitch * duration / log(glide) * (pow(glide, time / duration) - 1)
            let envelope: Double
            if time < attack {
                envelope = floorGain * pow(peakGain / floorGain, time / attack)
            } else {
                envelope = peakGain * pow(floorGain / peakGain, (time - attack) / (duration - attack))
            }
            samples.append(Float(sin(phase) * envelope))
        }
        return PCM.s16le(from: samples)
    }

    /// Delay before blip `index` (0 → `thinkingFirstDelay`; else uniform in min…max using `random` ∈ 0..<1).
    public static func thinkingDelay(index: Int, random: Double, tuning: VoiceTuning = .standard) -> Duration {
        if index == 0 { return tuning.thinkingFirstDelay }
        let span = tuning.thinkingIntervalMax - tuning.thinkingIntervalMin
        return tuning.thinkingIntervalMin + span * min(max(random, 0), 1)
    }

    private static func tone(_ frequency: Double, _ duration: Duration, _ gain: Float, _ rate: Int) -> Data {
        let count = sampleCount(duration, rate)
        let ramp = max(1, min(count / 2, rate / 250))
        var samples = [Float]()
        samples.reserveCapacity(count)
        for sample in 0..<count {
            let edge = min(sample, count - 1 - sample)
            let fade = edge < ramp ? Float(edge) / Float(ramp) : 1
            let value = Float(sin(2 * Double.pi * frequency * Double(sample) / Double(rate)))
            samples.append(value * gain * fade)
        }
        return PCM.s16le(from: samples)
    }

    private static func sampleCount(_ duration: Duration, _ rate: Int) -> Int {
        Int((seconds(duration) * Double(rate)).rounded())
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
