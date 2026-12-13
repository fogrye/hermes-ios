import Foundation
import HermesCore
import Testing

@testable import HermesVoice

/// Start, listening, transcribing and what happens to a transcript.
@MainActor
struct VoiceConversationTests {
    @Test func startConnectsThenListens() async {
        let rig = ConvRig()
        await rig.conversation.start()
        #expect(rig.audio.startCount == 1)
        #expect(rig.recognizer.prepareCount == 1)
        #expect(rig.speaker.prepareCount == 1)
        #expect(rig.phase == .listening)
        #expect(rig.audio.earconCount(.listening) == 1)
        #expect(await rig.waitForUtterance(count: 1))
        #expect(rig.recognizer.rates == [16000])
        await rig.teardown()
    }

    @Test func startFailureEndsWithTheMessage() async {
        let rig = ConvRig()
        rig.audio.startError = DictationError.noMicrophone
        await rig.conversation.start()
        #expect(await eventually { rig.log.ended != nil })
        #expect(rig.log.ended == .failed("No microphone is available."))
        #expect(rig.phase == .idle)
        await rig.teardown()
    }

    @Test func partialsBecomeTheUserText() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.conversation.handle(.partial("hel"))
        #expect(rig.conversation.userText == "hel")
        rig.conversation.handle(.partial("hello wor"))
        #expect(rig.conversation.userText == "hello wor")
        await rig.teardown()
    }

    @Test func idleRestartOpensAFreshUtterance() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.conversation.handle(.partial("mumble"))
        rig.conversation.handle(.idleRestart)
        #expect(rig.conversation.userText.isEmpty)
        #expect(await rig.waitForUtterance(count: 2))
        #expect(await eventually { rig.recognizer.utterances[0].cancelled })
        #expect(rig.phase == .listening)
        await rig.teardown()
    }

    @Test func emptyTranscriptGoesBackToListening() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.utter("")
        #expect(await rig.waitForUtterance(count: 2))
        #expect(rig.phase == .listening)
        #expect(rig.host.submits.isEmpty)
        await rig.teardown()
    }

    @Test func utteranceEndTranscribesAndSubmitsAVoiceTurn() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.conversation.handle(.utteranceEnded(forced: false))
        rig.recognizer.utterances[0].setResult(.success("hello there"))
        #expect(await eventually { rig.recognizer.utterances[0].finishCalls == 1 })
        #expect(await rig.waitFor(.thinking))
        #expect(rig.host.submits.count == 1)
        #expect(rig.host.submits.first?.text == "hello there")
        #expect(rig.host.submits.first?.origin == .voice(interrupted: false))
        #expect(rig.speaker.sessions.count == 1)
        await rig.teardown()
    }

    @Test func sendNowAfterSpeechFinishesTheUtterance() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.conversation.primaryAction()
        #expect(rig.recognizer.utterances[0].finishCalls == 0)
        rig.recognizer.utterances[0].setResult(.success("ok"))
        rig.conversation.handle(.level(0.5))
        rig.conversation.primaryAction()
        #expect(await rig.waitFor(.thinking))
        #expect(rig.host.submits.first?.text == "ok")
        await rig.teardown()
    }

    @Test func stopPhraseEndsInsteadOfSubmitting() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.utter("stop")
        #expect(await eventually { rig.log.ended != nil })
        #expect(rig.log.ended == .stopPhrase)
        #expect(rig.host.submits.isEmpty)
        #expect(rig.audio.stopCount == 1)
        await rig.teardown()
    }

    @Test func approvalPendingParksTheTextAndWaits() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.host.pendingInput = .approval
        await rig.utter("go ahead")
        #expect(await rig.waitFor(.waitingForUser))
        #expect(rig.host.parked == ["go ahead"])
        #expect(rig.host.submits.isEmpty)
        #expect(rig.audio.earconCount(.attention) == 1)
        await rig.teardown()
    }

    @Test func aRunningTurnIsAwaitedThenTheWordsAreParked() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.host.isTurnRunning = true
        await rig.utter("and also this")
        #expect(await eventually { rig.clock.waiterCount >= 2 })
        for _ in 0..<5 {
            await rig.settle()
            rig.clock.advance(.seconds(1))
        }
        #expect(await eventually { rig.host.parked == ["and also this"] })
        #expect(await eventually { rig.log.notices.contains("Hermes is still working. Your words are in the message field.") })
        #expect(await rig.waitFor(.listening))
        #expect(rig.host.submits.isEmpty)
        await rig.teardown()
    }

    @Test func aTurnThatEndsWhileWaitingIsSubmitted() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.host.isTurnRunning = true
        await rig.utter("next one")
        #expect(await eventually { rig.clock.waiterCount >= 2 })
        rig.host.isTurnRunning = false
        rig.clock.advance(.milliseconds(100))
        #expect(await rig.waitFor(.thinking))
        #expect(rig.host.submits.first?.text == "next one")
        await rig.teardown()
    }

    @Test func aFailedSubmitShowsTheErrorAndListens() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.host.submitError = ConvError(text: "Offline")
        await rig.utter("hello")
        #expect(await eventually { rig.log.notices.contains("Offline") })
        #expect(await rig.waitFor(.listening))
        #expect(rig.speaker.sessions.isEmpty)
        await rig.teardown()
    }

    @Test func aRecognizerFailureShowsANoticeAndListens() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.recognizer.utterances[0].setResult(.failure(DictationError.failed("boom")))
        rig.conversation.handle(.utteranceEnded(forced: false))
        #expect(await eventually { rig.log.notices.contains("Couldn't understand that. Try again.") })
        #expect(await rig.waitFor(.listening))
        await rig.teardown()
    }

    @Test func unavailableRecognitionEndsTheConversation() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.recognizer.utterances[0].setResult(.failure(DictationError.transcriptionUnavailable("none")))
        rig.conversation.handle(.utteranceEnded(forced: false))
        #expect(await eventually { rig.log.ended != nil })
        #expect(rig.log.ended == .failed("Speech recognition isn't available. Check Dictation in Settings."))
        await rig.teardown()
    }

    @Test func idleEndsAfterFiveMinutesWithoutSpeech() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.settle()
        rig.clock.advance(.seconds(299))
        await rig.settle()
        #expect(rig.log.ended == nil)
        rig.clock.advance(.seconds(2))
        #expect(await eventually { rig.log.ended != nil })
        #expect(rig.log.ended == .idle)
        #expect(rig.audio.earconCount(.ended) == 1)
        await rig.teardown()
    }

    @Test func endStopsEverythingAndEmitsTheReason() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.submitTurn()
        await rig.conversation.end()
        #expect(await eventually { rig.log.ended == .user })
        #expect(rig.phase == .idle)
        #expect(rig.session?.stopCount == 1)
        #expect(rig.audio.stopCount == 1)
        #expect(rig.audio.earconCount(.ended) == 1)
        #expect(await eventually { rig.log.finished })
        rig.clock.releaseAll()
    }

    @Test func muteCancelsTheUtteranceAndUnmuteReopensIt() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.conversation.setMuted(true)
        #expect(rig.audio.inputMuted == [true])
        #expect(rig.conversation.isMuted)
        #expect(await eventually { rig.recognizer.utterances[0].cancelled })
        await rig.settle()
        #expect(rig.recognizer.utterances.count == 1)
        rig.conversation.setMuted(false)
        #expect(await rig.waitForUtterance(count: 2))
        await rig.teardown()
    }

    @Test func muteKeepsSpeakingTheReply() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.submitTurn()
        rig.conversation.setMuted(true)
        rig.session?.emit(.audio(pcm: Data([1, 0, 2, 0]), sampleRate: 24000))
        #expect(await rig.waitFor(.speaking))
        #expect(rig.audio.played.contains { $0.pcm == Data([1, 0, 2, 0]) })
        await rig.teardown()
    }

    @Test func holdToTalkOpensOnPressAndSubmitsOnRelease() async {
        let rig = ConvRig(options: ConvRig.options(inputMode: .holdToTalk))
        await rig.conversation.start()
        await rig.settle()
        #expect(rig.recognizer.utterances.isEmpty)
        rig.conversation.holdBegan()
        #expect(await rig.waitForUtterance(count: 1))
        rig.recognizer.utterances[0].setResult(.success("held words"))
        rig.conversation.holdEnded()
        #expect(await rig.waitFor(.thinking))
        #expect(rig.host.submits.first?.text == "held words")
        await rig.teardown()
    }
}
