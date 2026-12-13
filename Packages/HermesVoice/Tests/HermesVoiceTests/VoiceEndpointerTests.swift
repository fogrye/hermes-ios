import Foundation
import Testing

@testable import HermesVoice

struct VoiceEndpointerTests {
    private let origin = ContinuousClock.now

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        origin + .milliseconds(milliseconds)
    }

    private func makeEndpointer(hold: Duration = .milliseconds(1250), tuning: VoiceTuning = .standard) -> VoiceEndpointer {
        var endpointer = VoiceEndpointer(silenceHold: hold, tuning: tuning)
        endpointer.reset(at: at(0))
        return endpointer
    }

    @Test func endsTheUtteranceAfterTheSilenceHold() {
        var endpointer = makeEndpointer()
        #expect(endpointer.level(0.2, at: at(17)) == nil)
        #expect(endpointer.heardSpeech)
        #expect(endpointer.level(0, at: at(33)) == nil)
        #expect(endpointer.level(0, at: at(1282)) == nil)
        #expect(endpointer.level(0, at: at(1283)) == .utteranceEnded(forced: false))
    }

    @Test func speechClearsTheSilenceRun() {
        var endpointer = makeEndpointer()
        _ = endpointer.level(0.2, at: at(10))
        _ = endpointer.level(0, at: at(20))
        #expect(endpointer.level(0.1, at: at(1000)) == nil)
        #expect(endpointer.level(0, at: at(1010)) == nil)
        #expect(endpointer.level(0, at: at(2200)) == nil)
        #expect(endpointer.level(0, at: at(2260)) == .utteranceEnded(forced: false))
    }

    @Test func idleSilenceRestartsTheUtterance() {
        var tuning = VoiceTuning.standard
        tuning.idleRestart = .seconds(1)
        var endpointer = makeEndpointer(tuning: tuning)
        #expect(endpointer.level(0, at: at(999)) == nil)
        #expect(endpointer.level(0, at: at(1000)) == .idleRestart)
        #expect(!endpointer.heardSpeech)
    }

    @Test func noSpeechUsesTheTwelveSecondIdleWindowByDefault() {
        var endpointer = makeEndpointer()
        #expect(endpointer.level(0.01, at: at(11999)) == nil)
        #expect(endpointer.level(0.01, at: at(12000)) == .idleRestart)
    }

    @Test func continuousSpeechIsCutAtTheMaximumLength() {
        var endpointer = makeEndpointer()
        #expect(endpointer.level(0.5, at: at(59000)) == nil)
        #expect(endpointer.level(0.5, at: at(60000)) == .utteranceEnded(forced: true))
    }

    @Test func recognizerActivityCountsAsSpeech() {
        var endpointer = makeEndpointer()
        #expect(endpointer.level(0, at: at(100)) == nil)
        endpointer.noteRecognizerActivity(at: at(200))
        #expect(endpointer.heardSpeech)
        #expect(endpointer.level(0, at: at(300)) == nil)
        #expect(endpointer.level(0, at: at(1550)) == .utteranceEnded(forced: false))
    }

    @Test func reportsOnceUntilReset() {
        var endpointer = makeEndpointer()
        _ = endpointer.level(0.3, at: at(10))
        #expect(endpointer.level(0, at: at(20)) == nil)
        #expect(endpointer.level(0, at: at(2000)) == .utteranceEnded(forced: false))
        #expect(endpointer.level(0, at: at(2100)) == nil)
        endpointer.reset(at: at(3000))
        #expect(!endpointer.heardSpeech)
        #expect(endpointer.level(0.3, at: at(3010)) == nil)
        #expect(endpointer.heardSpeech)
    }

    @Test func theConfiguredHoldWins() {
        var endpointer = makeEndpointer(hold: .milliseconds(800))
        _ = endpointer.level(0.3, at: at(0))
        _ = endpointer.level(0, at: at(16))
        #expect(endpointer.level(0, at: at(815)) == nil)
        #expect(endpointer.level(0, at: at(816)) == .utteranceEnded(forced: false))
    }
}
