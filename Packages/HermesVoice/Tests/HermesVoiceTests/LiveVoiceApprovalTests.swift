import Foundation
import HermesCore
import Testing
@testable import HermesVoice

/// Approvals by voice in a live conversation: the voice is told to ask, the words are judged by the app.
@MainActor
struct LiveVoiceApprovalTests {
    private func instructions(_ rig: LiveRig) -> [String] {
        rig.peer.sent(type: "session.instructions.append").compactMap { $0["content"] as? String }
    }

    private func commentary(_ rig: LiveRig) -> [String] {
        rig.peer.sent(type: "session.commentary.append").compactMap { $0["content"] as? String }
    }

    private func prompt(_ id: String = "a1") -> VoiceApprovalPrompt {
        VoiceApprovalPrompt(id: id, summary: "run the command ls")
    }

    /// A delegation is running, its first utterance is judged, and an approval is pending and announced.
    private func awaiting(options: VoiceOptions = VoiceOptions()) async -> LiveRig {
        let rig = LiveRig(options: options)
        rig.host.isTurnRunning = true
        _ = await rig.started()
        rig.peer.receiveTranscript(user: true, "Run ls", end: 1000)
        rig.peer.receiveDelegation("d1")
        await rig.clock.advance(by: .milliseconds(1600))
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = prompt()
        await rig.clock.advance(by: .milliseconds(200))
        return rig
    }

    /// Says `words` as one utterance and waits for it to be judged.
    private func say(_ words: String, _ rig: LiveRig) async {
        rig.peer.receiveTranscript(user: true, words)
        await rig.clock.advance(by: .milliseconds(1600))
    }

    @Test func theVoiceIsToldToAskOnceAndTheBarAsksForAnAnswer() async {
        let rig = await awaiting()
        let told = instructions(rig).filter { $0.contains("approval") }
        #expect(told.count == 1)
        #expect(told.first?.contains("run the command ls") == true)
        #expect(told.first?.contains("approve or deny") == true)
        #expect(rig.conversation.awaitsVoiceApproval)
        #expect(rig.conversation.phase == .waitingForUser)
        await rig.clock.advance(by: .milliseconds(600))
        #expect(instructions(rig).filter { $0.contains("approval") }.count == 1)
    }

    @Test func theBarKeepsAskingWhileTheVoiceSpeaks() async {
        let rig = await awaiting()
        rig.peer.onSpeakingChanged?(true)
        await rig.clock.settle()
        #expect(rig.conversation.phase == .waitingForUser)
        #expect(rig.conversation.awaitsVoiceApproval)
    }

    @Test func anApprovalIsAskedAboutEvenWhenNoDelegationIsOpen() async {
        let rig = await LiveRig().started()
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = prompt()
        await rig.clock.advance(by: .milliseconds(400))
        #expect(instructions(rig).filter { $0.contains("approval") }.count == 1)
        #expect(rig.conversation.phase == .waitingForUser)
    }

    @Test func approveAnswersTheApprovalAndTheVoiceIsToldTheOutcome() async {
        let rig = await awaiting()
        await say("Approve.", rig)
        #expect(rig.host.approvalAnswers.count == 1)
        #expect(rig.host.approvalAnswers.first?.choice == .once)
        #expect(rig.host.approvalAnswers.first?.requestID == "a1")
        #expect(instructions(rig).last?.contains("approved") == true)
        #expect(!rig.conversation.awaitsVoiceApproval)
    }

    @Test func denyAnswersDenyAndTheVoiceIsToldSo() async {
        let rig = await awaiting()
        await say("deny", rig)
        #expect(rig.host.approvalAnswers.first?.choice == .deny)
        #expect(instructions(rig).last?.contains("denied") == true)
    }

    @Test func aSentenceThatContainsYesNeverApproves() async {
        let rig = await awaiting()
        await say("yes please run it", rig)
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(rig.conversation.awaitsVoiceApproval)
    }

    @Test func anApprovalThatArrivedAfterTheUtteranceBeganIsNotAnswered() async {
        let rig = LiveRig()
        rig.host.isTurnRunning = true
        _ = await rig.started()
        rig.peer.receiveTranscript(user: true, "Run ls", end: 1000)
        rig.peer.receiveDelegation("d1")
        await rig.clock.advance(by: .milliseconds(1600))
        // "approve" begins while nothing is pending…
        rig.peer.receiveTranscript(user: true, "approve")
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = prompt()
        // …and is judged with an approval that was not there when it began.
        await rig.clock.advance(by: .milliseconds(1600))
        #expect(rig.host.approvalAnswers.isEmpty)
    }

    @Test func whileTheSpokenRequestDelegatesApproveIsTheAnswerNotAnotherRequest() async {
        let rig = await awaiting()
        rig.peer.receiveTranscript(user: false, "Hermes needs your approval to run ls. Approve or deny?")
        rig.peer.receiveTranscript(user: true, "Approve.")
        rig.peer.receiveDelegation("d2")
        await rig.clock.settle()
        #expect(rig.host.approvalAnswers.count == 1)
        #expect(rig.host.submits.count == 1)
        #expect(commentary(rig).last?.contains("approved") == true)
        #expect(rig.peer.sent(type: "session.commentary.append").last?["delegation_id"] as? String == "d2")
    }

    @Test func aStopPhraseStillEndsTheSession() async {
        let rig = await awaiting()
        await say("Stop.", rig)
        #expect(rig.log.ended == [.stopPhrase])
        #expect(rig.host.approvalAnswers.isEmpty)
    }

    @Test func settingOffKeepsTheOldBehaviour() async {
        let rig = await awaiting(options: VoiceOptions(approveByVoice: false))
        #expect(!instructions(rig).contains { $0.contains("approval") })
        #expect(!rig.conversation.awaitsVoiceApproval)
        await say("approve", rig)
        #expect(rig.host.approvalAnswers.isEmpty)
        let thinking = rig.peer.sent(type: "session.thinking.append").compactMap { $0["content"] as? String }
        #expect(thinking.contains("Hermes is waiting for the user to answer a request on the phone screen."))
    }

    @Test func aNewApprovalIsAskedAboutAfterTheFirstWasAnswered() async {
        let rig = await awaiting()
        await say("approve", rig)
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = prompt("a2")
        await rig.clock.advance(by: .milliseconds(200))
        #expect(instructions(rig).filter { $0.contains("approval") }.count == 2)
        await say("no", rig)
        #expect(rig.host.approvalAnswers.map(\.requestID) == ["a1", "a2"])
    }
}
