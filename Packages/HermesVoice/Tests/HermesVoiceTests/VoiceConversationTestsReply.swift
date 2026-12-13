import Foundation
import HermesCore
import Testing

@testable import HermesVoice

private func segment(_ id: String, _ text: String, streaming: Bool = true) -> VoiceReplySegment {
    VoiceReplySegment(id: id, text: text, isStreaming: streaming)
}

/// The reply: feeding the speaker, playback, barge-in, pending input.
@MainActor
struct VoiceConversationReplyTests {
    private func thinkingRig(options: VoiceOptions = ConvRig.options()) async -> ConvRig {
        let rig = ConvRig(options: options)
        await rig.startListening()
        await rig.submitTurn()
        return rig
    }

    @Test func thinkingSoundBlipsAfterTheFirstDelay() async {
        let rig = await thinkingRig()
        #expect(await eventually { rig.clock.waiterCount >= 2 })
        rig.clock.advance(.milliseconds(400))
        #expect(await eventually { rig.audio.played.contains { $0.pcm == VoiceTones.thinkingBlip(index: 0) } })
        await rig.teardown()
    }

    @Test func noSoundsWhenDisabled() async {
        let rig = await thinkingRig(options: ConvRig.options(sounds: false))
        await rig.tick(3)
        rig.clock.advance(.seconds(2))
        await rig.settle()
        #expect(rig.audio.played.isEmpty)
        await rig.teardown()
    }

    @Test func replyIsFedIncrementallyWithASeparatorBetweenSegments() async {
        let rig = await thinkingRig()
        rig.host.segments = [segment("a", "Hello")]
        await rig.tick()
        rig.host.segments = [segment("a", "Hello world.")]
        await rig.tick()
        rig.host.segments = [segment("a", "Hello world.", streaming: false), segment("b", "Second part.")]
        await rig.tick()
        #expect(rig.session?.appended == ["Hello", " world.", "\n\nSecond part."])
        #expect(rig.session?.finishCount == 0)
        await rig.teardown()
    }

    @Test func finishIsSentExactlyOnceWhenTheTurnEnds() async {
        let rig = await thinkingRig()
        rig.host.segments = [segment("a", "Done.", streaming: false)]
        rig.host.isTurnRunning = false
        await rig.tick(3)
        #expect(rig.session?.appended == ["Done."])
        #expect(rig.session?.finishCount == 1)
        await rig.teardown()
    }

    @Test func utf16SuffixesSurviveEmoji() async {
        let rig = await thinkingRig()
        rig.host.segments = [segment("a", "Hi 👋")]
        await rig.tick()
        rig.host.segments = [segment("a", "Hi 👋 there")]
        await rig.tick()
        #expect(rig.session?.appended == ["Hi 👋", " there"])
        await rig.teardown()
    }

    @Test func firstAudioStartsSpeakingAndIsPlayed() async {
        let rig = await thinkingRig()
        let chunk = Data([1, 0, 2, 0])
        rig.session?.emit(.audio(pcm: chunk, sampleRate: 22050))
        #expect(await rig.waitFor(.speaking))
        #expect(rig.audio.played.contains { $0.pcm == chunk && $0.rate == 22050 })
        #expect(!rig.conversation.thinking.isPlaying)
        await rig.teardown()
    }

    @Test func finishedDrainsThenListensAgain() async {
        let rig = await thinkingRig()
        rig.session?.emit(.audio(pcm: Data([1, 0]), sampleRate: 24000))
        #expect(await rig.waitFor(.speaking))
        rig.session?.emit(.finished)
        #expect(await rig.waitFor(.listening))
        #expect(rig.audio.drainedCount == 1)
        #expect(rig.audio.earconCount(.listening) == 2)
        #expect(await rig.waitForUtterance(count: 2))
        await rig.teardown()
    }

    @Test func aSpeechFailureShowsANoticeAndListensWhenTheTurnEnded() async {
        let rig = await thinkingRig()
        rig.host.isTurnRunning = false
        rig.session?.emit(.failed(beforeAudio: true))
        #expect(await rig.waitFor(.listening))
        #expect(rig.audio.earconCount(.error) == 1)
        #expect(await eventually { rig.log.notices.contains("Couldn't speak this reply.") })
        await rig.teardown()
    }

    @Test func aSpeechFailureWhileTheTurnRunsKeepsWaiting() async {
        let rig = await thinkingRig()
        rig.session?.emit(.failed(beforeAudio: true))
        #expect(await eventually { rig.log.notices.contains("Couldn't speak this reply.") })
        #expect(rig.phase == .thinking)
        rig.host.isTurnRunning = false
        await rig.tick()
        #expect(await rig.waitFor(.listening))
        await rig.teardown()
    }

    @Test func approvalWhileThinkingWaitsForTheUser() async {
        let rig = await thinkingRig()
        rig.host.pendingInput = .approval
        await rig.tick()
        #expect(await rig.waitFor(.waitingForUser))
        #expect(rig.audio.earconCount(.attention) == 1)
        await rig.teardown()
    }

    @Test func aQuestionIsAnsweredByVoice() async {
        let rig = await thinkingRig()
        rig.host.pendingInput = .question
        await rig.tick()
        #expect(await rig.waitFor(.waitingForUser))
        #expect(await rig.waitForUtterance(count: 2))
        await rig.utter("blue")
        #expect(await eventually { rig.host.submits.count == 2 })
        #expect(rig.host.submits.last?.text == "blue")
        #expect(rig.host.submits.last?.origin == .voice(interrupted: false))
        #expect(await rig.waitFor(.thinking))
        #expect(rig.speaker.sessions.count == 2)
        await rig.teardown()
    }

    @Test func waitingContinuesAsThinkingWhenTheRequestIsAnswered() async {
        let rig = await thinkingRig()
        rig.host.pendingInput = .approval
        await rig.tick()
        #expect(await rig.waitFor(.waitingForUser))
        rig.host.pendingInput = .none
        await rig.tick()
        #expect(await rig.waitFor(.thinking))
        await rig.teardown()
    }

    @Test func waitingEndsInListeningOnceTheTurnHasEndedAndBeenSpoken() async {
        let rig = ConvRig()
        rig.speaker.setAutoFinish(true)
        await rig.startListening()
        await rig.submitTurn()
        rig.host.pendingInput = .approval
        await rig.tick()
        #expect(await rig.waitFor(.waitingForUser))
        rig.host.pendingInput = .none
        rig.host.isTurnRunning = false
        await rig.tick()
        #expect(await rig.waitFor(.listening))
        await rig.teardown()
    }

    // MARK: Barge-in and interrupt

    private func speakingRig() async -> ConvRig {
        let rig = await thinkingRig()
        rig.host.segments = [segment("a", "The quick brown fox jumps over the lazy dog.")]
        await rig.tick()
        rig.session?.emit(.audio(pcm: Data([1, 0]), sampleRate: 24000))
        _ = await rig.waitFor(.speaking)
        return rig
    }

    @Test func bargingInDuringSpeechStopsItAndMarksTheNextTurnInterrupted() async {
        let rig = await speakingRig()
        rig.conversation.handle(.bargeIn(duringPlayback: true))
        #expect(rig.phase == .listening)
        #expect(rig.audio.stopPlaybackCount >= 1)
        #expect(await eventually { rig.session?.stopCount == 1 })
        #expect(await eventually { rig.host.interruptCount == 1 })
        #expect(await rig.waitForUtterance(count: 2))
        await rig.utter("what about cats")
        #expect(await eventually { rig.host.submits.count == 2 })
        #expect(rig.host.submits.last?.origin == .voice(interrupted: true))
        await rig.teardown()
    }

    @Test func theNextTurnAfterAnInterruptedOneIsTypedAsNormalAgain() async {
        let rig = await speakingRig()
        rig.conversation.handle(.bargeIn(duringPlayback: true))
        #expect(await rig.waitForUtterance(count: 2))
        await rig.utter("what about cats")
        #expect(await eventually { rig.host.submits.count == 2 })
        #expect(await eventually { rig.speaker.sessions.count == 2 && rig.phase == .thinking })
        rig.host.isTurnRunning = false
        rig.session?.emit(.finished)
        #expect(await rig.waitFor(.listening))
        #expect(await rig.waitForUtterance(count: 3))
        await rig.utter("and dogs")
        #expect(await eventually { rig.host.submits.count == 3 })
        #expect(rig.host.submits.last?.origin == .voice(interrupted: false))
        await rig.teardown()
    }

    @Test func aTranscriptThatEchoesTheReplyIsDropped() async {
        let rig = await speakingRig()
        rig.conversation.handle(.bargeIn(duringPlayback: true))
        #expect(await rig.waitForUtterance(count: 2))
        await rig.utter("the quick brown fox jumps over the lazy dog")
        #expect(await rig.waitForUtterance(count: 3))
        #expect(rig.host.submits.count == 1)
        #expect(rig.phase == .listening)
        await rig.teardown()
    }

    @Test func bargeInIsIgnoredWhenDisabledOrMuted() async {
        let disabled = ConvRig(options: ConvRig.options(bargeIn: false))
        await disabled.startListening()
        await disabled.submitTurn()
        disabled.conversation.handle(.bargeIn(duringPlayback: false))
        #expect(disabled.phase == .thinking)
        await disabled.teardown()

        let muted = await thinkingRig()
        muted.conversation.setMuted(true)
        muted.conversation.handle(.bargeIn(duringPlayback: false))
        #expect(muted.phase == .thinking)
        await muted.teardown()
    }

    @Test func theButtonInterruptsAndTheNextTurnIsMarked() async {
        let rig = await thinkingRig()
        rig.conversation.primaryAction()
        #expect(rig.phase == .listening)
        #expect(await eventually { rig.host.interruptCount == 1 })
        #expect(await eventually { rig.session?.stopCount == 1 })
        #expect(await rig.waitForUtterance(count: 2))
        await rig.utter("never mind, something else")
        #expect(await eventually { rig.host.submits.count == 2 })
        #expect(rig.host.submits.last?.origin == .voice(interrupted: true))
        await rig.teardown()
    }

    @Test func holdToTalkNeverEndsAnUtteranceBySilence() async {
        let clock = ConvClock()
        let pipeline = VoiceInputPipeline(silenceHold: .milliseconds(1250), now: clock.voiceClock)
        let log = ConvReportLog(pipeline.reports)
        let (frames, sink) = AsyncStream.makeStream(of: VoiceMicFrame.self)
        await pipeline.start(frames: frames)
        let utterance = ConvFakeUtterance()
        pipeline.send(.mode(.hold, utterance: utterance, preroll: false))
        #expect(await eventuallyAsync { await pipeline.currentMode == .hold })
        sink.yield(ConvPCM.frame(loud: true))
        #expect(await eventuallyAsync { utterance.appended.count == 1 })
        for index in 2...5 {
            clock.advance(.seconds(20))
            sink.yield(ConvPCM.frame(loud: false))
            #expect(await eventuallyAsync { utterance.appended.count == index })
        }
        #expect(!log.all.contains(.utteranceEnded(forced: false)))
        #expect(!log.all.contains(.utteranceEnded(forced: true)))
        #expect(!log.all.contains(.idleRestart))
        await pipeline.stop()
    }
}
