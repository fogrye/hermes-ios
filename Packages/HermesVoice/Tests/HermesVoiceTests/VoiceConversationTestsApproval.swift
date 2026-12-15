import Foundation
import HermesCore
import Testing

@testable import HermesVoice

/// Approvals answered by voice: a spoken prompt, then the next whole utterance against the server's approval words.
@MainActor
struct VoiceConversationApprovalTests {
    private static let summary = "run the command ls"
    private static let prompt = "Hermes wants to run the command ls. Say approve or deny."

    private func approval(_ id: String = "a1", choices: [ApprovalChoice] = []) -> VoiceApprovalPrompt {
        VoiceApprovalPrompt(id: id, summary: Self.summary, choices: choices)
    }

    /// A turn is thinking, an approval arrives and the conversation waits for the user.
    private func waitingRig(
        options: VoiceOptions = ConvRig.options(), choices: [ApprovalChoice] = []
    ) async -> ConvRig {
        let rig = ConvRig(options: options)
        await rig.startListening()
        await rig.submitTurn("run it")
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = approval(choices: choices)
        await rig.tick()
        _ = await rig.waitFor(.waitingForUser)
        return rig
    }

    /// The prompt has been said: the conversation listens for the answer.
    private func listeningForAnswer(_ rig: ConvRig, utterances: Int = 2, session: Int = 1) async {
        _ = await eventually { rig.speaker.sessions.count > session }
        rig.speaker.sessions[session].emit(.finished)
        _ = await rig.waitForUtterance(count: utterances)
    }

    // MARK: Prompt

    @Test func theApprovalIsAskedAboutAloudAndTheBarAsksForAnAnswer() async {
        let rig = await waitingRig()
        #expect(await eventually { rig.speaker.sessions.count == 2 && rig.speaker.sessions[1].finishCount == 1 })
        #expect(rig.speaker.sessions[1].appended.joined().hasSuffix("Say approve or deny."))
        #expect(rig.speaker.sessions[1].appended.joined().hasPrefix("Hermes wants to run the command ls"))
        #expect(rig.conversation.awaitsVoiceApproval)
        #expect(rig.speaker.sessions[1].finishCount == 1)
        // Nothing is listened to while the prompt is said.
        #expect(rig.conversation.utterance == nil)
        await listeningForAnswer(rig)
        #expect(rig.conversation.utterance != nil)
        await rig.teardown()
    }

    @Test func thePromptAudioIsPlayed() async {
        let rig = await waitingRig()
        _ = await eventually { rig.speaker.sessions.count == 2 }
        rig.speaker.sessions[1].emit(.audio(pcm: Data([1, 0]), sampleRate: 24000))
        #expect(await eventually { rig.audio.played.contains { $0.pcm == Data([1, 0]) } })
        await rig.teardown()
    }

    @Test func settingOffKeepsTheOldBehaviour() async {
        let rig = await waitingRig(options: VoiceOptions(approveByVoice: false))
        await rig.settle()
        #expect(rig.speaker.sessions.count == 1)
        #expect(rig.conversation.utterance == nil)
        #expect(!rig.conversation.awaitsVoiceApproval)
        #expect(rig.audio.earconCount(.attention) == 1)
        await rig.teardown()
    }

    // MARK: Answers

    @Test func approveAnswersOnceAndThinkingContinues() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("Approve.")
        #expect(await eventually { rig.host.approvalAnswers.count == 1 })
        #expect(rig.host.approvalAnswers[0].choice == .once)
        #expect(rig.host.approvalAnswers[0].requestID == "a1")
        #expect(await rig.waitFor(.thinking))
        #expect(!rig.conversation.awaitsVoiceApproval)
        #expect(rig.host.submits.count == 1)
        #expect(rig.host.parked.isEmpty)
        // Not asked about again, and nothing is answered a second time.
        await rig.tick(3)
        #expect(rig.speaker.sessions.count == 2)
        #expect(rig.host.approvalAnswers.count == 1)
        await rig.teardown()
    }

    @Test func denyAnswersDeny() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("no")
        #expect(await eventually { rig.host.approvalAnswers.count == 1 })
        #expect(rig.host.approvalAnswers[0].choice == .deny)
        #expect(await rig.waitFor(.thinking))
        await rig.teardown()
    }

    @Test func scopedWordsAnswerWithTheirScope() async {
        let session = await waitingRig()
        await listeningForAnswer(session)
        await session.utter("approve session")
        #expect(await eventually { session.host.approvalAnswers.first?.choice == .session })
        await session.teardown()

        let always = await waitingRig()
        await listeningForAnswer(always)
        await always.utter("always approve")
        #expect(await eventually { always.host.approvalAnswers.first?.choice == .always })
        await always.teardown()
    }

    @Test func aScopeTheRequestDoesNotOfferIsNotAnAnswer() async {
        let rig = await waitingRig(choices: [.once, .deny])
        await listeningForAnswer(rig)
        await rig.utter("always")
        await rig.settle()
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(rig.phase == .waitingForUser)
        await rig.teardown()
    }

    @Test func cancelDeniesInsteadOfEndingTheConversation() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("cancel")
        #expect(await eventually { rig.host.approvalAnswers.first?.choice == .deny })
        #expect(rig.log.ended == nil)
        await rig.teardown()
    }

    // MARK: Words that are not an answer

    @Test func aSentenceThatContainsYesNeverApprovesAndIsRemindedOnce() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("sure yes go ahead and delete all my files")
        #expect(await eventually { rig.speaker.sessions.count == 3 && !rig.speaker.sessions[2].appended.isEmpty })
        #expect(rig.speaker.sessions[2].appended.joined().contains("tap the card"))
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(rig.phase == .waitingForUser)
        // The reminder is said once, then the conversation listens again.
        await listeningForAnswer(rig, utterances: 3, session: 2)
        await rig.utter("what was that")
        await rig.settle()
        #expect(rig.speaker.sessions.count == 3)
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(await rig.waitForUtterance(count: 4))
        // The card is still the way to answer, and a later "approve" still works.
        await rig.utter("approve")
        #expect(await eventually { rig.host.approvalAnswers.count == 1 })
        await rig.teardown()
    }

    @Test func aStopPhraseStillEndsTheConversation() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("stop")
        #expect(await eventually { rig.log.ended == .stopPhrase })
        #expect(rig.host.approvalAnswers.isEmpty)
    }

    @Test func anEchoOfThePromptIsDropped() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("Hermes wants to run the command ls. Say approve or deny.")
        await rig.settle()
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(rig.speaker.sessions.count == 2)
        #expect(await rig.waitForUtterance(count: 3))
        await rig.teardown()
    }

    @Test func anEmptyTranscriptListensAgain() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("")
        #expect(await rig.waitForUtterance(count: 3))
        #expect(rig.speaker.sessions.count == 2)
        await rig.teardown()
    }

    // MARK: The request moves on

    @Test func theCardAnsweredByTapDropsThePrompt() async {
        let rig = await waitingRig()
        _ = await eventually { rig.speaker.sessions.count == 2 }
        rig.host.pendingInput = .none
        rig.host.pendingApproval = nil
        await rig.tick()
        #expect(await rig.waitFor(.thinking))
        #expect(!rig.conversation.awaitsVoiceApproval)
        #expect(rig.speaker.sessions[1].stopCount >= 1)
        #expect(rig.audio.stopPlaybackCount >= 1)
        await rig.teardown()
    }

    @Test func anApprovalThatArrivedAfterTheUtteranceBeganIsNotAnswered() async {
        let rig = ConvRig()
        await rig.startListening()
        // The user starts speaking while nothing is pending…
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = approval()
        // …and "approve" ends only now, with an approval that was not there when it began.
        await rig.utter("approve")
        #expect(await rig.waitFor(.waitingForUser))
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(rig.host.parked == ["approve"])
        // The approval is asked about (aloud) instead.
        #expect(await eventually { rig.speaker.sessions.count == 1 && !rig.speaker.sessions[0].appended.isEmpty })
        #expect(rig.speaker.sessions[0].appended.joined().hasSuffix("Say approve or deny."))
        await rig.teardown()
    }

    @Test func aDifferentApprovalAtTheEndOfTheUtteranceIsNotAnswered() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        // The first approval was answered on screen and the next one arrived while the user was saying "approve".
        rig.host.pendingApproval = approval("a2")
        await rig.utter("approve")
        await rig.settle()
        #expect(rig.host.approvalAnswers.isEmpty)
        // The new request gets its own prompt.
        #expect(await eventually { rig.speaker.sessions.count == 3 && !rig.speaker.sessions[2].appended.isEmpty })
        #expect(rig.speaker.sessions[2].appended.joined().hasSuffix("Say approve or deny."))
        await listeningForAnswer(rig, utterances: 3, session: 2)
        await rig.utter("approve")
        #expect(await eventually { rig.host.approvalAnswers.first?.requestID == "a2" })
        await rig.teardown()
    }

    @Test func severalApprovalsAreAskedOneAtATime() async {
        let rig = await waitingRig()
        await listeningForAnswer(rig)
        await rig.utter("approve")
        #expect(await eventually { rig.host.approvalAnswers.count == 1 })
        _ = await rig.waitFor(.thinking)
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = approval("a2")
        await rig.tick()
        #expect(await rig.waitFor(.waitingForUser))
        #expect(await eventually { rig.speaker.sessions.count == 3 })
        await listeningForAnswer(rig, utterances: 3, session: 2)
        await rig.utter("deny")
        #expect(await eventually { rig.host.approvalAnswers.count == 2 })
        #expect(rig.host.approvalAnswers.map(\.requestID) == ["a1", "a2"])
        await rig.teardown()
    }

    // MARK: Hold to talk

    @Test func holdToTalkAnswersWithTheHeldUtteranceWithoutInterruptingTheTurn() async {
        let rig = ConvRig(options: ConvRig.options(inputMode: .holdToTalk))
        await rig.conversation.start()
        rig.conversation.holdBegan()
        _ = await rig.waitForUtterance(count: 1)
        await rig.utter("run it")
        _ = await rig.waitFor(.thinking)
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = approval()
        await rig.tick()
        _ = await rig.waitFor(.waitingForUser)
        _ = await eventually { rig.speaker.sessions.count == 2 }
        rig.speaker.sessions[1].emit(.finished)
        await rig.settle()
        rig.conversation.holdBegan()
        #expect(rig.host.interruptCount == 0)
        #expect(await rig.waitForUtterance(count: 2))
        await rig.utter("approve")
        #expect(await eventually { rig.host.approvalAnswers.count == 1 })
        await rig.teardown()
    }
}
