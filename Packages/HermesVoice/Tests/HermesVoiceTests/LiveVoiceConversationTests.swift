import Foundation
import HermesCore
import Testing
@testable import HermesVoice

@MainActor
struct LiveVoiceConversationTests {
    private func closedJSON(_ reason: String?, seconds: Double?) -> String {
        var object: [String: Any] = ["type": "session.closed"]
        if let reason { object["reason"] = reason }
        if let seconds { object["usage"] = ["seconds": seconds] }
        return LiveFakePeer.json(object)
    }

    private func commentary(_ rig: LiveRig) -> [String] {
        rig.peer.sent(type: "session.commentary.append").compactMap { $0["content"] as? String }
    }

    private func thinking(_ rig: LiveRig) -> [String] {
        rig.peer.sent(type: "session.thinking.append").compactMap { $0["content"] as? String }
    }

    /// A started session with one user utterance and an open delegation `d1`.
    private func delegated(_ rig: LiveRig) async {
        _ = await rig.started()
        rig.peer.receiveTranscript(user: true, "Look at the folder", end: 1000)
        rig.peer.receiveDelegation("d1")
        await rig.clock.settle()
    }

    // MARK: start

    @Test func startSendsTheOfferWithSeedHistoryAndProfileThenAcceptsTheAnswer() async {
        var options = VoiceOptions()
        options.profile = "bot-adam"
        let rig = LiveRig(options: options)
        rig.host.seed = [VoiceLiveHistoryMessage(role: .user, text: "earlier")]
        rig.peer.offer = "v=0\r\no=offer\r\n"
        #expect(rig.conversation.phase == .idle)

        await rig.conversation.start()
        let created = await rig.service.created
        #expect(created.count == 1)
        #expect(created.first?.sdpOffer == "v=0\r\no=offer\r\n")
        #expect(created.first?.history == rig.host.seed)
        #expect(created.first?.profile == "bot-adam")
        #expect(rig.peer.answers == ["answer-sdp"])
        #expect(rig.conversation.phase == .listening)
    }

    @Test func sessionOnTheActiveProfileSendsNoProfile() async {
        let rig = LiveRig()
        await rig.conversation.start()
        #expect(await rig.service.created.first?.profile == nil)
    }

    @Test func startFailureEndsWithTheErrorTextAndClosesThePeer() async {
        let rig = LiveRig()
        rig.peer.offerError = LiveTestError(errorDescription: "Missing local SDP offer")
        await rig.conversation.start()
        await rig.clock.settle()
        #expect(rig.log.ended == [.failed("Couldn't start GPT-Live. Missing local SDP offer")])
        #expect(rig.conversation.phase == .idle)
        #expect(rig.peer.closeCount == 1)
    }

    @Test func serviceFailureEndsTheSessionToo() async {
        let rig = LiveRig()
        await rig.service.setFailure(LiveTestError(errorDescription: "No OpenAI key"))
        await rig.conversation.start()
        await rig.clock.settle()
        #expect(rig.log.ended == [.failed("Couldn't start GPT-Live. No OpenAI key")])
        #expect(rig.peer.answers.isEmpty)
    }

    // MARK: server close

    @Test func serverCloseReasonsAreNamedOrPassedThroughVerbatim() async {
        let lost = await LiveRig().started()
        lost.peer.receive(closedJSON("connection_lost", seconds: 127))
        await lost.clock.settle()
        #expect(lost.log.ended == [.closedByServer("The connection was lost. (127s)")])

        let quota = await LiveRig().started()
        quota.peer.receive(closedJSON("quota_exhausted", seconds: 12))
        await quota.clock.settle()
        #expect(quota.log.ended == [.closedByServer("quota_exhausted (12s)")])

        let plain = await LiveRig().started()
        plain.peer.receive(closedJSON(nil, seconds: nil))
        await plain.clock.settle()
        #expect(plain.log.ended == [.closedByServer("The voice session ended.")])
        #expect(plain.peer.closeCount == 1)
        #expect(plain.peer.sent(type: "session.close").isEmpty)
        #expect(plain.conversation.phase == .idle)
    }

    @Test func transportDropEndsWithConnectionLost() async {
        let rig = await LiveRig().started()
        rig.peer.onDisconnected?()
        await rig.clock.settle()
        #expect(rig.log.ended == [.closedByServer("The connection was lost.")])
        #expect(rig.peer.closeCount == 1)
    }

    @Test func vendorErrorsBecomeNoticesAndExpectedNoiseIsIgnored() async {
        let rig = await LiveRig().started()
        rig.peer.receive(#"{"type":"error","error":{"code":"context_injection_incomplete","message":"late"}}"#)
        rig.peer.receive(#"{"type":"error","error":{"code":"rate","message":"Slow down"}}"#)
        rig.peer.receive(#"{"type":"something.else"}"#)
        await rig.clock.settle()
        #expect(rig.log.notices == ["Slow down"])
        #expect(rig.conversation.phase == .listening)
    }

    // MARK: transcript, phase

    @Test func userTextIsTheUsersLatestWordsAndStaysWhileTheVoiceAnswers() async {
        let rig = await LiveRig().started()
        #expect(rig.conversation.userText.isEmpty)
        rig.peer.receiveTranscript(user: false, "Hi, how can I help?")
        #expect(rig.conversation.userText.isEmpty)
        #expect(!rig.conversation.hasHeardSpeech)
        rig.peer.receiveTranscript(user: true, "What is ")
        #expect(rig.conversation.hasHeardSpeech)
        rig.peer.receiveTranscript(user: true, "this?")
        #expect(rig.conversation.userText == "What is this?")
        rig.peer.receiveTranscript(user: false, "A test.")
        #expect(rig.conversation.userText == "What is this?")
        #expect(!rig.conversation.hasHeardSpeech)
        rig.peer.receiveTranscript(user: true, "Thanks")
        #expect(rig.conversation.userText == "Thanks")
    }

    @Test func levelsFromThePeerReachTheMeterAndMuteSilencesTheMicrophone() async {
        let rig = await LiveRig().started()
        rig.peer.onLevels?(0.4, 0.1)
        #expect(rig.conversation.levels.input == 0.4)
        #expect(rig.conversation.levels.output == 0.1)
        rig.conversation.setMuted(true)
        #expect(rig.conversation.levels.input == 0)
        rig.peer.onLevels?(0.4, 0.2)
        #expect(rig.conversation.levels.input == 0)
        #expect(rig.conversation.levels.output == 0.2)
    }

    @Test func phaseFollowsSpeakingDelegationAndPendingInput() async {
        let rig = await LiveRig().started()
        rig.peer.onSpeakingChanged?(true)
        #expect(rig.conversation.phase == .speaking)
        rig.peer.onLevels?(0, 0.3)
        #expect(rig.conversation.levels.output == 0.3)
        rig.peer.onSpeakingChanged?(false)
        #expect(rig.conversation.phase == .listening)
        #expect(rig.conversation.levels.output == 0)

        rig.host.isTurnRunning = true
        rig.peer.receiveDelegation()
        await rig.clock.settle()
        #expect(rig.conversation.phase == .thinking)
        rig.host.pendingInput = .approval
        await rig.clock.advance(by: .milliseconds(200))
        #expect(rig.conversation.phase == .waitingForUser)
        rig.host.pendingInput = .none
        await rig.clock.advance(by: .milliseconds(200))
        #expect(rig.conversation.phase == .thinking)
    }

    @Test func audioPauseShowsPausedAndResumeRecomputes() async {
        let rig = await LiveRig().started()
        rig.peer.onAudioPaused?(true)
        #expect(rig.conversation.phase == .paused(.interrupted))
        rig.peer.onAudioPaused?(false)
        #expect(rig.conversation.phase == .listening)
    }

    // MARK: delegation

    @Test func delegationSubmitsTheUsersWordsWithTheSpokenExchangeAsContext() async {
        let rig = LiveRig()
        await delegated(rig)
        #expect(rig.host.submits.count == 1)
        let submit = rig.host.submits[0]
        #expect(submit.text == "Look at the folder")
        guard case .voiceLive(let context) = submit.origin else {
            Issue.record("expected a voiceLive origin")
            return
        }
        #expect(context.contains("User: Look at the folder"))
        #expect(rig.conversation.phase == .thinking)
    }

    @Test func spokenStopPhraseInADelegationEndsInsteadOfSubmitting() async {
        let rig = await LiveRig().started()
        rig.peer.receiveTranscript(user: true, "Stop.")
        rig.peer.receiveDelegation()
        await rig.clock.settle()
        #expect(rig.host.submits.isEmpty)
        #expect(rig.log.ended == [.stopPhrase])
        #expect(rig.peer.sent(type: "session.close").count == 1)
    }

    @Test func supersedingDelegationInterruptsTheRunningTurnBeforeSubmitting() async {
        let rig = LiveRig()
        rig.host.isTurnRunning = true
        await delegated(rig)
        #expect(rig.host.calls == ["interrupt", "submit"])
        #expect(rig.host.interruptCount == 1)
    }

    @Test func idleHostIsNotInterrupted() async {
        let rig = LiveRig()
        await delegated(rig)
        #expect(rig.host.interruptCount == 0)
    }

    @Test func unreachableHermesIsReportedToTheVoiceAndClearsTheDelegation() async {
        let rig = LiveRig()
        rig.host.submitError = LiveTestError(errorDescription: "offline")
        await delegated(rig)
        #expect(commentary(rig) == ["Sorry, I could not reach Hermes for that request."])
        #expect(rig.peer.sent(type: "session.commentary.append").first?["delegation_id"] as? String == "d1")
        #expect(rig.conversation.phase == .listening)
    }

    // MARK: relay

    @Test func newToolLabelsAndPendingInputAreAnnouncedOnce() async {
        let rig = LiveRig()
        rig.host.isTurnRunning = true
        await delegated(rig)
        rig.host.toolLabel = "terminal"
        rig.host.pendingInput = .approval
        await rig.clock.advance(by: .milliseconds(200))
        await rig.clock.advance(by: .milliseconds(200))
        #expect(thinking(rig) == [
            "Hermes is working: terminal. Not done yet.",
            "Hermes is waiting for the user to answer a request on the phone screen."
        ])
        rig.host.toolLabel = "browser"
        await rig.clock.advance(by: .milliseconds(200))
        #expect(thinking(rig).last == "Hermes is working: browser. Not done yet.")
    }

    @Test func streamingReplyIsRelayedOnlyUpToTheLastSentenceBoundaryThenTheRest() async {
        let rig = LiveRig()
        rig.host.isTurnRunning = true
        await delegated(rig)
        rig.host.segments = [VoiceReplySegment(id: "a1", text: "Hello there my friend. I am still going", isStreaming: true)]
        await rig.clock.advance(by: .milliseconds(200))
        #expect(commentary(rig) == ["Hello there my friend."])

        rig.host.segments = [
            VoiceReplySegment(id: "a1", text: "Hello there my friend. I am still going and finishing. Tail", isStreaming: true)
        ]
        await rig.clock.advance(by: .milliseconds(200))
        #expect(commentary(rig) == ["Hello there my friend.", "I am still going and finishing."])
        #expect(rig.conversation.phase == .thinking)

        rig.host.isTurnRunning = false
        rig.host.segments = [
            VoiceReplySegment(id: "a1", text: "Hello there my friend. I am still going and finishing. Tail end", isStreaming: false)
        ]
        await rig.clock.advance(by: .milliseconds(200))
        #expect(commentary(rig) == ["Hello there my friend.", "I am still going and finishing.", "Tail end"])
        #expect(rig.conversation.phase == .listening)
        #expect(thinking(rig).isEmpty)
    }

    @Test func segmentsAreJoinedWithABlankLineAndRepliesOfThePreviousTurnAreSkipped() async {
        let rig = LiveRig()
        rig.host.segments = [VoiceReplySegment(id: "old", text: "Yesterday's answer.", isStreaming: false)]
        await delegated(rig)
        // The previous reply stays until the new user row replaces it; it must not be relayed.
        await rig.clock.advance(by: .milliseconds(200))
        #expect(commentary(rig).isEmpty)

        rig.host.isTurnRunning = true
        rig.host.segments = [
            VoiceReplySegment(id: "n1", text: "First part.", isStreaming: false),
            VoiceReplySegment(id: "n2", text: "Second part.", isStreaming: false)
        ]
        await rig.clock.advance(by: .milliseconds(200))
        rig.host.isTurnRunning = false
        await rig.clock.advance(by: .milliseconds(200))
        #expect(commentary(rig).joined(separator: " ").contains("First part."))
        #expect(commentary(rig).joined(separator: " ").contains("Second part."))
        #expect(!commentary(rig).joined().contains("Yesterday"))
    }

    @Test func turnEndedWithoutAReplyReportsNoSpokenResultOnceItStayedIdle() async {
        let rig = LiveRig()
        rig.host.isTurnRunning = true
        await delegated(rig)
        rig.host.isTurnRunning = false
        await rig.clock.advance(by: .seconds(2))
        // A turn that has not reported its start yet looks idle too: not finished yet.
        #expect(thinking(rig).isEmpty)
        #expect(rig.conversation.phase == .thinking)
        await rig.clock.advance(by: .seconds(2))
        #expect(thinking(rig) == ["Hermes finished that request without a spoken result."])
        #expect(rig.conversation.phase == .listening)
    }

    @Test func aTurnNeverSeenRunningSettlesOnlyAfterTheGrace() async {
        let rig = LiveRig()
        await delegated(rig)
        await rig.clock.advance(by: .seconds(14))
        #expect(rig.conversation.phase == .thinking)
        #expect(thinking(rig).isEmpty)
        await rig.clock.advance(by: .seconds(2))
        #expect(thinking(rig) == ["Hermes finished that request without a spoken result."])
        #expect(rig.conversation.phase == .listening)
    }

    // MARK: utterance judge

    @Test func settledStopUtteranceEndsTheConversation() async {
        let rig = await LiveRig().started()
        rig.peer.receiveTranscript(user: true, "Sto")
        rig.peer.receiveTranscript(user: true, "p.")
        await rig.clock.advance(by: .milliseconds(1400))
        #expect(rig.log.ended.isEmpty)
        await rig.clock.advance(by: .milliseconds(200))
        #expect(rig.log.ended == [.stopPhrase])
    }

    @Test func aRequestThatStartsWithStopIsNotAStopCommand() async {
        let rig = await LiveRig().started()
        rig.peer.receiveTranscript(user: true, "Stop the container")
        await rig.clock.advance(by: .seconds(3))
        #expect(rig.log.ended.isEmpty)
        #expect(rig.conversation.phase == .listening)
    }

    @Test func newFragmentsRestartTheJudgeTimer() async {
        let rig = await LiveRig().started()
        rig.peer.receiveTranscript(user: true, "stop")
        await rig.clock.advance(by: .milliseconds(1000))
        rig.peer.receiveTranscript(user: true, " it")
        await rig.clock.advance(by: .milliseconds(1000))
        #expect(rig.log.ended.isEmpty)
        await rig.clock.advance(by: .seconds(1))
        #expect(rig.log.ended == [.stopPhrase])
    }

    // MARK: controls

    @Test func muteTogglesTheMicrophoneAndNotifiesTheVoice() async {
        let rig = await LiveRig().started()
        rig.conversation.setMuted(true)
        #expect(rig.conversation.isMuted)
        #expect(rig.peer.micEnabled == [false])
        #expect(rig.peer.sent(type: "session.input_audio.mute").count == 1)
        rig.conversation.setMuted(false)
        #expect(!rig.conversation.isMuted)
        #expect(rig.peer.micEnabled == [false, true])
        #expect(rig.peer.sent(type: "session.input_audio.unmute").count == 1)
    }

    @Test func primaryActionWhileListeningAsksTheVoiceToAnswer() async {
        let rig = await LiveRig().started()
        rig.conversation.primaryAction()
        let instructions = rig.peer.sent(type: "session.instructions.append")
        #expect(instructions.count == 1)
        #expect(instructions.first?["content"] as? String == "The user has finished speaking. Respond now to what they said.")
    }

    @Test func primaryActionWhileThinkingInterruptsTheRunningTurn() async {
        let rig = LiveRig()
        rig.host.isTurnRunning = true
        await delegated(rig)
        rig.host.calls.removeAll()
        rig.conversation.primaryAction()
        await rig.clock.settle()
        #expect(rig.host.calls == ["interrupt"])
        #expect(rig.peer.sent(type: "session.instructions.append").isEmpty)
    }

    // MARK: end

    @Test func endAsksForCloseEmitsAtOnceAndClosesThePeerWhenTheServerConfirms() async {
        let rig = await LiveRig().started()
        await rig.conversation.end()
        await rig.clock.settle()
        #expect(rig.log.ended == [.user])
        #expect(rig.conversation.phase == .idle)
        #expect(rig.peer.sent(type: "session.close").count == 1)
        #expect(rig.peer.micEnabled.last == false)
        #expect(rig.peer.closeCount == 0)

        rig.peer.receive(closedJSON("close_requested", seconds: 30))
        await rig.clock.settle()
        #expect(rig.peer.closeCount == 1)
        #expect(rig.log.ended == [.user])
    }

    @Test func peerIsClosedAfterTheCloseTimeoutWithoutAConfirmation() async {
        let rig = await LiveRig().started()
        await rig.conversation.end()
        await rig.clock.advance(by: .seconds(14))
        #expect(rig.peer.closeCount == 0)
        await rig.clock.advance(by: .seconds(2))
        #expect(rig.peer.closeCount == 1)
    }

    @Test func endWithoutAnOpenChannelClosesImmediately() async {
        let rig = await LiveRig().started()
        rig.peer.sendResult = false
        await rig.conversation.end()
        await rig.clock.settle()
        #expect(rig.peer.closeCount == 1)
        #expect(rig.log.ended == [.user])
    }

    @Test func endingTwiceEmitsOnce() async {
        let rig = await LiveRig().started()
        await rig.conversation.end()
        await rig.conversation.end()
        await rig.clock.settle()
        #expect(rig.log.ended == [.user])
    }

    @Test func endingStopsTheRelay() async {
        let rig = LiveRig()
        rig.host.isTurnRunning = true
        await delegated(rig)
        await rig.conversation.end()
        rig.host.toolLabel = "terminal"
        await rig.clock.advance(by: .seconds(1))
        #expect(thinking(rig).isEmpty)
    }
}
