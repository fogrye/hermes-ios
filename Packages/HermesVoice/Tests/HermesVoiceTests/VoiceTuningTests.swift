import Testing

@testable import HermesVoice

@Suite("VoiceTuning")
struct VoiceTuningTests {
    @Test func standardValuesAreUsable() {
        let tuning = VoiceTuning.standard
        #expect(tuning.speechLevel > 0)
        #expect(tuning.bargeMinTrigger < tuning.playbackMinTrigger)
        #expect(tuning.playbackMinTrigger < tuning.triggerCeiling)
        #expect(tuning.thinkingIntervalMin <= tuning.thinkingIntervalMax)
        #expect(tuning.liveBufferKeep < tuning.liveBufferMax)
        #expect(tuning.resumeDelays.count == 4)
    }
}
