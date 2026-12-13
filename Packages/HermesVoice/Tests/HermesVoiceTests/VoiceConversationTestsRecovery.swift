import Foundation
import HermesCore
import Testing

@testable import HermesVoice

/// Interruptions, a lost connection, audio failure, and the input pipeline itself.
@MainActor
struct VoiceConversationRecoveryTests {
    @Test func anInterruptionPausesAndResumesWithTheLadder() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.audio.emit(.interruptionBegan)
        #expect(await rig.waitFor(.paused(.interrupted)))
        #expect(await eventually { rig.recognizer.utterances[0].cancelled })
        rig.audio.resumeFailures = 2
        rig.audio.emit(.interruptionEnded)
        #expect(await eventually { rig.audio.resumeCalls == 1 })
        await rig.settle()
        rig.clock.advance(.milliseconds(500))
        #expect(await eventually { rig.audio.resumeCalls == 2 })
        await rig.settle()
        #expect(rig.phase == .paused(.interrupted))
        rig.clock.advance(.seconds(1))
        #expect(await rig.waitFor(.listening))
        #expect(rig.audio.resumeCalls == 3)
        #expect(await rig.waitForUtterance(count: 2))
        await rig.teardown()
    }

    @Test func staysPausedWhenEveryResumeAttemptFailsThenResumesOnTap() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.audio.emit(.interruptionBegan)
        #expect(await rig.waitFor(.paused(.interrupted)))
        rig.audio.resumeFailures = 99
        rig.audio.emit(.interruptionEnded)
        for delay in [Duration.milliseconds(500), .seconds(1), .seconds(2)] {
            await rig.settle()
            rig.clock.advance(delay)
        }
        #expect(await eventually { rig.audio.resumeCalls == 4 })
        await rig.settle()
        #expect(rig.phase == .paused(.interrupted))
        rig.audio.resumeFailures = 0
        rig.conversation.primaryAction()
        #expect(await rig.waitFor(.listening))
        await rig.teardown()
    }

    @Test func anInterruptionWhileThinkingResumesThinking() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.submitTurn()
        rig.audio.emit(.interruptionBegan)
        #expect(await rig.waitFor(.paused(.interrupted)))
        #expect(rig.audio.stopPlaybackCount >= 1)
        rig.audio.emit(.interruptionEnded)
        #expect(await rig.waitFor(.thinking))
        await rig.teardown()
    }

    @Test func audioArrivingWhilePausedIsNotPlayed() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.submitTurn()
        rig.audio.emit(.interruptionBegan)
        #expect(await rig.waitFor(.paused(.interrupted)))
        rig.session?.emit(.audio(pcm: Data([9, 0]), sampleRate: 24000))
        await rig.settle()
        #expect(!rig.audio.played.contains { $0.pcm == Data([9, 0]) })
        await rig.teardown()
    }

    @Test func goingOfflinePausesAndReconnectingContinues() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.host.isConnected = false
        await rig.tick()
        #expect(await rig.waitFor(.paused(.offline)))
        #expect(rig.audio.stopPlaybackCount == 0)
        rig.host.isConnected = true
        await rig.tick()
        #expect(await rig.waitFor(.listening))
        #expect(await rig.waitForUtterance(count: 2))
        await rig.teardown()
    }

    @Test func offlineWhileWaitingForAReplyReturnsToIt() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.submitTurn()
        rig.host.isConnected = false
        await rig.tick()
        #expect(await rig.waitFor(.paused(.offline)))
        rig.host.isConnected = true
        await rig.tick()
        #expect(await rig.waitFor(.thinking))
        await rig.teardown()
    }

    @Test func anAudioFailurePausesAndTheButtonRetries() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.audio.emit(.failed("engine"))
        #expect(await rig.waitFor(.paused(.audioFailed)))
        rig.conversation.primaryAction()
        #expect(await rig.waitFor(.listening))
        #expect(rig.audio.startCount == 2)
        await rig.teardown()
    }

    @Test func aFailedRetryStaysPausedWithANotice() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.audio.emit(.failed("engine"))
        #expect(await rig.waitFor(.paused(.audioFailed)))
        rig.audio.startError = DictationError.failed("Microphone busy")
        rig.conversation.primaryAction()
        #expect(await eventually { rig.log.notices.contains("Microphone busy") })
        #expect(rig.phase == .paused(.audioFailed))
        await rig.teardown()
    }

    // MARK: Pipeline

    @Test func silenceAfterSpeechEndsACapturedUtterance() async {
        let clock = ConvClock()
        let pipeline = VoiceInputPipeline(silenceHold: .milliseconds(1250), now: clock.voiceClock)
        let log = ConvReportLog(pipeline.reports)
        let (frames, sink) = AsyncStream.makeStream(of: VoiceMicFrame.self)
        await pipeline.start(frames: frames)
        let utterance = ConvFakeUtterance()
        pipeline.send(.mode(.capture, utterance: utterance, preroll: false))
        #expect(await eventuallyAsync { await pipeline.currentMode == .capture })
        sink.yield(ConvPCM.frame(loud: true))
        #expect(await eventuallyAsync { utterance.appended.count == 1 })
        sink.yield(ConvPCM.frame(loud: false))
        #expect(await eventuallyAsync { utterance.appended.count == 2 })
        clock.advance(.milliseconds(1300))
        sink.yield(ConvPCM.frame(loud: false))
        #expect(await eventuallyAsync { log.all.contains(.utteranceEnded(forced: false)) })
        #expect(await eventuallyAsync { await pipeline.currentMode == .off })
        await pipeline.stop()
    }

    @Test func utterancePartialsAreReported() async {
        let clock = ConvClock()
        let pipeline = VoiceInputPipeline(silenceHold: .milliseconds(1250), now: clock.voiceClock)
        let log = ConvReportLog(pipeline.reports)
        let (frames, _) = AsyncStream.makeStream(of: VoiceMicFrame.self)
        await pipeline.start(frames: frames)
        let utterance = ConvFakeUtterance()
        pipeline.send(.mode(.capture, utterance: utterance, preroll: false))
        #expect(await eventuallyAsync { await pipeline.currentMode == .capture })
        utterance.emitPartial("hello")
        #expect(await eventuallyAsync { log.all.contains(.partial("hello")) })
        await pipeline.stop()
    }

    @Test func aBargeUtteranceIsPrefedTheLastEightHundredMilliseconds() async {
        let clock = ConvClock()
        let pipeline = VoiceInputPipeline(silenceHold: .milliseconds(1250), now: clock.voiceClock)
        let (frames, sink) = AsyncStream.makeStream(of: VoiceMicFrame.self)
        await pipeline.start(frames: frames)
        pipeline.send(.mode(.monitor, utterance: nil, preroll: false))
        #expect(await eventuallyAsync { await pipeline.currentMode == .monitor })
        for _ in 0..<12 { sink.yield(ConvPCM.frame(loud: false)) }
        #expect(await eventuallyAsync { await pipeline.bufferedBytes == 12 * 3200 })
        let utterance = ConvFakeUtterance()
        pipeline.send(.mode(.capturingBarge, utterance: utterance, preroll: true))
        #expect(await eventuallyAsync { !utterance.appended.isEmpty })
        #expect(utterance.appended.first?.count == 25600)
        await pipeline.stop()
    }

    @Test func aLoudMonitorTripsABargeIn() async {
        let clock = ConvClock()
        let pipeline = VoiceInputPipeline(silenceHold: .milliseconds(1250), now: clock.voiceClock)
        let log = ConvReportLog(pipeline.reports)
        let (frames, sink) = AsyncStream.makeStream(of: VoiceMicFrame.self)
        await pipeline.start(frames: frames)
        pipeline.send(.mode(.monitor, utterance: nil, preroll: false))
        #expect(await eventuallyAsync { await pipeline.currentMode == .monitor })
        for step in 0..<12 {
            sink.yield(ConvPCM.frame(loud: false))
            #expect(await eventuallyAsync { await pipeline.bufferedBytes >= (step + 1) * 3200 })
            clock.advance(.milliseconds(100))
        }
        for step in 12..<24 {
            sink.yield(ConvPCM.frame(loud: true))
            #expect(await eventuallyAsync { await pipeline.bufferedBytes >= (step + 1) * 3200 })
            clock.advance(.milliseconds(100))
        }
        #expect(await eventuallyAsync { log.all.contains(.bargeIn(duringPlayback: false)) })
        await pipeline.stop()
    }

    /// The conversation parks the pipeline between the trip and the barge capture; a short phrase that is already over by then
    /// must still end by silence (the detector must not have to trip a second time).
    @Test func aBargeCaptureOpenedAfterTheUserStoppedTalkingStillEndsBySilence() async {
        let clock = ConvClock()
        let pipeline = VoiceInputPipeline(silenceHold: .milliseconds(1250), now: clock.voiceClock)
        let log = ConvReportLog(pipeline.reports)
        let (frames, sink) = AsyncStream.makeStream(of: VoiceMicFrame.self)
        await pipeline.start(frames: frames)
        pipeline.send(.mode(.monitor, utterance: nil, preroll: false))
        #expect(await eventuallyAsync { await pipeline.currentMode == .monitor })
        for step in 0..<12 {
            sink.yield(ConvPCM.frame(loud: false))
            #expect(await eventuallyAsync { await pipeline.bufferedBytes >= (step + 1) * 3200 })
            clock.advance(.milliseconds(100))
        }
        for step in 12..<24 {
            sink.yield(ConvPCM.frame(loud: true))
            #expect(await eventuallyAsync { await pipeline.bufferedBytes >= (step + 1) * 3200 })
            clock.advance(.milliseconds(100))
        }
        #expect(await eventuallyAsync { log.all.contains(.bargeIn(duringPlayback: false)) })
        pipeline.send(.mode(.off, utterance: nil, preroll: false))
        let utterance = ConvFakeUtterance()
        pipeline.send(.mode(.capturingBarge, utterance: utterance, preroll: true))
        #expect(await eventuallyAsync { await pipeline.currentMode == .capturingBarge })
        for step in 24..<40 {
            sink.yield(ConvPCM.frame(loud: false))
            #expect(await eventuallyAsync { await pipeline.bufferedBytes >= (step + 1) * 3200 })
            clock.advance(.milliseconds(100))
        }
        #expect(await eventuallyAsync { log.all.contains(.utteranceEnded(forced: false)) })
        await pipeline.stop()
    }
}
