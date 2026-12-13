import Foundation
import Testing

@testable import HermesVoice

/// Feeds a detector a level every 16 ms, like the Desktop test's `advance`.
private struct PureBargeRig {
    var detector: BargeInDetector
    let origin = ContinuousClock.now
    var elapsed = 0
    var events: [(event: BargeInDetector.Event, at: Int)] = []
    var playing = false
    var level: Float = 0

    init(silenceHold: Duration = .milliseconds(1250)) {
        detector = BargeInDetector(silenceHold: silenceHold)
        detector.reset(at: origin)
    }

    mutating func advance(_ milliseconds: Int) {
        var done = 0
        while done < milliseconds {
            done += 16
            elapsed += 16
            if let event = detector.level(level, isPlaying: playing, at: origin + .milliseconds(elapsed)) {
                events.append((event, elapsed))
            }
        }
    }

    var tripped: [Bool] {
        events.compactMap { if case .tripped(let during) = $0.event { during } else { nil } }
    }
}

struct BargeInDetectorTests {
    /// Quiet room, then reply audio starts and the user talks over it at `speechLevel`.
    private func talkOverPlayback(_ speechLevel: Float) -> [Bool] {
        var rig = PureBargeRig()
        rig.advance(600)
        rig.playing = true
        rig.advance(700)
        rig.level = speechLevel
        rig.advance(800)
        return rig.tripped
    }

    @Test func aQuietHeadsetCannotInterruptPlaybackAtTheStockSensitivity() {
        #expect(talkOverPlayback(0.095).isEmpty)
    }

    @Test func loudSpeechInterruptsPlayback() {
        let loud = VoiceTuning.standard.playbackMinTrigger + 0.03
        #expect(talkOverPlayback(loud) == [true])
        #expect(talkOverPlayback(0.2) == [true])
    }

    @Test func triggerIsCappedSoSpeechStaysReachable() {
        #expect(talkOverPlayback(0.4) == [true])
    }

    @Test func playbackOnsetGraceSuppressesTheStartTransient() {
        var rig = PureBargeRig()
        rig.advance(600)
        rig.playing = true
        rig.level = 0.4
        rig.advance(320)
        #expect(rig.events.isEmpty)
        rig.advance(900)
        #expect(rig.tripped == [true])
    }

    @Test func speechInAQuietGapUsesTheQuietRoomTrigger() {
        var rig = PureBargeRig()
        rig.advance(600)
        rig.playing = true
        rig.advance(700)
        // Playback ends; the same level that playback could not trip is genuine speech in the quiet gap.
        rig.playing = false
        rig.level = 0.095
        rig.advance(600)
        #expect(rig.tripped == [false])
    }

    @Test func quietRoomSpeechTripsWithoutPlayback() {
        var rig = PureBargeRig()
        rig.advance(600)
        rig.level = 0.2
        rig.advance(500)
        #expect(rig.tripped == [false])
    }

    @Test func aNoisyRoomRaisesTheTrigger() {
        var rig = PureBargeRig()
        rig.level = 0.1
        rig.advance(600) // calibrates a 0.1 floor: trigger = 0.35
        rig.level = 0.3
        rig.advance(300)
        #expect(rig.events.isEmpty)
        rig.level = 0.5
        rig.advance(500)
        #expect(rig.tripped == [false])
    }

    @Test func silenceAfterTheTripEndsTheCapturedUtteranceOnce() {
        var rig = PureBargeRig(silenceHold: .milliseconds(1250))
        rig.advance(600)
        rig.level = 0.2
        rig.advance(500)
        rig.level = 0
        let before = rig.events.count
        rig.advance(1100)
        #expect(rig.events.count == before)
        rig.advance(300)
        #expect(rig.events.count == before + 1)
        #expect(rig.events.last?.event == .utteranceEnded)
        rig.advance(2000)
        #expect(rig.events.count == before + 1)
    }

    @Test func continuousSpeechIsBoundedByTheUtteranceMaximum() {
        var rig = PureBargeRig()
        rig.advance(600)
        rig.level = 0.2
        rig.advance(29_500)
        #expect(rig.events.count == 1)
        let trippedAt = rig.events[0].at
        rig.advance(1_500)
        #expect(rig.events.count == 2)
        #expect(rig.events[1].event == .utteranceEnded)
        #expect(rig.events[1].at - trippedAt >= 30_000)
        #expect(rig.events[1].at - trippedAt < 30_000 + 32)
    }

    @Test func resetRearmsTheDetector() {
        var rig = PureBargeRig()
        rig.advance(600)
        rig.level = 0.2
        rig.advance(500)
        #expect(rig.tripped.count == 1)
        rig.detector.reset(at: rig.origin + .milliseconds(rig.elapsed))
        rig.level = 0
        rig.advance(600)
        rig.level = 0.2
        rig.advance(500)
        #expect(rig.tripped.count == 2)
    }

    @Test func nothingTripsBeforeCalibrationEnds() {
        var rig = PureBargeRig()
        rig.level = 0.5
        rig.advance(300)
        #expect(rig.events.isEmpty)
    }
}
