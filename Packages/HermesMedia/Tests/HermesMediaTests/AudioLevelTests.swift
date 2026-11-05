import Testing
@testable import HermesMedia

@Suite("Audio level")
struct AudioLevelTests {
    @Test(arguments: [
        (Float(0), Float(1)),
        (Float(-50), Float(0)),
        (Float(-25), Float(0.5)),
        (Float(-60), Float(0)),      // below the floor clamps
        (Float(-160), Float(0)),     // AVAudioRecorder's "silence" value
        (Float(6), Float(1)),        // above full scale clamps
        (-Float.infinity, Float(0)), // digital silence
        (Float.nan, Float(0)),
    ])
    func decibelsMapToUnitRange(decibels: Float, expected: Float) {
        #expect(abs(AudioLevel.normalized(decibels: decibels) - expected) < 0.0001)
    }

    @Test func mappingIsMonotonic() {
        var previous: Float = -1
        for decibels in stride(from: Float(-70), through: 0, by: 1) {
            let level = AudioLevel.normalized(decibels: decibels)
            #expect(level >= previous)
            previous = level
        }
    }

    @Test func smoothingRisesFasterThanItFalls() {
        let up = AudioLevel.smoothed(previous: 0, target: 1)
        let down = 1 - AudioLevel.smoothed(previous: 1, target: 0)
        #expect(up > down)
        #expect(up < 1 && down > 0)
        #expect(AudioLevel.smoothed(previous: 0.4, target: 0.4) == 0.4)
    }

    @Test func speechNeedsMinimumDurationAndAudiblePeak() {
        #expect(AudioLevel.containsSpeech(duration: 1, peakLevel: 0.5))
        #expect(!AudioLevel.containsSpeech(duration: 0.39, peakLevel: 0.9))
        #expect(AudioLevel.containsSpeech(duration: 0.4, peakLevel: 0.9))
        #expect(!AudioLevel.containsSpeech(duration: 3, peakLevel: AudioLevel.silenceThreshold))
        #expect(AudioLevel.containsSpeech(duration: 3, peakLevel: AudioLevel.silenceThreshold + 0.01))
        #expect(!AudioLevel.containsSpeech(duration: 3, peakLevel: 0))
    }
}
