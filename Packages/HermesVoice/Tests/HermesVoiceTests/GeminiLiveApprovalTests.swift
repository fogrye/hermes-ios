import Foundation
import HermesCore
import Testing
@testable import HermesVoice

/// Approving by voice with Gemini Live, through the real `GeminiLiveTransport` framing (`realtimeInput` / `clientContent` /
/// `toolCall` frames on a fake socket): what Gemini is sent when an approval becomes pending, what the bar says, and how the
/// user's words (Gemini's `inputTranscription`) answer it, whatever Gemini does with the same words itself.
@MainActor
struct GeminiLiveApprovalTests {
    private let prompt = VoiceApprovalPrompt(id: "a1", summary: "run the command ls")

    private func handOff(_ rig: GeminiRig, id: String = "c1", _ request: String) async {
        await rig.receive(["toolCall": ["functionCalls": [["id": id, "name": "ask_hermes", "args": ["request": request]]]]])
    }

    private func hears(_ rig: GeminiRig, _ words: String) async {
        await rig.receive(["serverContent": ["inputTranscription": ["text": words]]])
    }

    /// Gemini finished a turn of its own: `text` spoken, then `turnComplete`.
    private func says(_ rig: GeminiRig, _ text: String) async {
        let pcm = Data(repeating: 1, count: 4800).base64EncodedString()
        await rig.receive(["serverContent": [
            "modelTurn": ["parts": [["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": pcm]]]],
            "outputTranscription": ["text": text],
        ]])
        await rig.receive(["serverContent": ["turnComplete": true]])
    }

    private func approvalPending(_ rig: GeminiRig) {
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = prompt
    }

    /// The model-facing texts: the ones that ask for a spoken turn and the quiet context.
    private func told(_ rig: GeminiRig) -> [String] {
        let context = rig.sent("clientContent").compactMap { frame -> String? in
            let turns = (frame["clientContent"] as? [String: Any])?["turns"] as? [[String: Any]]
            return ((turns?.first?["parts"] as? [[String: Any]])?.first?["text"]) as? String
        }
        return rig.sentText() + context
    }

    /// Texts that ask Gemini to say the approval question.
    private func announcements(_ rig: GeminiRig) -> [String] {
        rig.sentText().filter { $0.contains("approve or deny") }
    }

    /// Gemini was asked for something that needs approval, and Hermes' turn is waiting for it. (Gemini speaks a notice only
    /// once the user has been quiet for a moment, hence the waits.)
    private func awaiting() async -> GeminiRig {
        let rig = await GeminiRig().started()
        await hears(rig, "Run ls")
        await handOff(rig, "Run ls")
        rig.host.isTurnRunning = true
        await rig.clock.advance(by: .milliseconds(1600))
        approvalPending(rig)
        await rig.clock.advance(by: .seconds(3))
        return rig
    }

    /// The user says `words` and the answer is judged and told to Gemini.
    private func answers(_ rig: GeminiRig, _ words: String) async {
        await hears(rig, words)
        await rig.clock.advance(by: .milliseconds(1600))
        await rig.clock.advance(by: .seconds(2))
    }

    @Test("an approval that blocks the delegated turn is announced to Gemini as a result it says word for word, once, and the bar asks")
    func announcesAndTheBarAsks() async {
        let rig = await awaiting()
        let said = announcements(rig)
        #expect(said.count == 1)
        // Gemini's persona says a "[Task result]" word for word; a "[System]" note is only background it may leave unsaid.
        #expect(said.first?.hasPrefix("[Task result] ") == true)
        #expect(said.first?.contains("run the command ls") == true)
        #expect(rig.conversation.awaitsVoiceApproval)
        #expect(rig.conversation.phase == .waitingForUser)
        await rig.clock.advance(by: .seconds(3))
        #expect(announcements(rig).count == 1)
    }

    @Test("an approval is announced and shown even when no delegation is open any more")
    func announcedWithoutADelegation() async {
        let rig = await GeminiRig().started()
        approvalPending(rig)
        await rig.clock.advance(by: .milliseconds(400))
        #expect(announcements(rig).count == 1)
        #expect(rig.conversation.awaitsVoiceApproval)
        #expect(rig.conversation.phase == .waitingForUser)
        // The card was tapped: the bar goes back to listening.
        rig.host.pendingInput = .none
        rig.host.pendingApproval = nil
        await rig.clock.advance(by: .milliseconds(400))
        #expect(!rig.conversation.awaitsVoiceApproval)
        #expect(rig.conversation.phase == .listening)
    }

    @Test("a turn that has not reported its start yet does not end the delegation: its approval is announced later")
    func aSlowStartKeepsTheDelegation() async {
        let rig = await GeminiRig().started()
        rig.host.isTurnRunning = true
        await handOff(rig, "approve please gem1")
        // Delivered, but the turn's first event has not come yet: nothing is running for a moment.
        rig.host.isTurnRunning = false
        await rig.clock.advance(by: .seconds(2))
        #expect(!told(rig).contains { $0.contains("finished that request") })
        rig.host.isTurnRunning = true
        approvalPending(rig)
        await rig.clock.advance(by: .milliseconds(400))
        #expect(announcements(rig).count == 1)
        #expect(rig.conversation.phase == .waitingForUser)
    }

    @Test("the user's \"approve\" answers the approval, and the outcome reaches Gemini as quiet context, not a spoken turn")
    func approveAnswers() async {
        let rig = await awaiting()
        await answers(rig, "Approve.")
        #expect(rig.host.approvalAnswers.map(\.choice) == [.once])
        #expect(rig.host.approvalAnswers.map(\.requestID) == ["a1"])
        #expect(!rig.conversation.awaitsVoiceApproval)
        #expect(told(rig).last?.contains("approved") == true)
        #expect(!rig.sentText().contains { $0.contains("approved") })
    }

    @Test("deny answers deny")
    func denyAnswers() async {
        let rig = await awaiting()
        await answers(rig, "Deny")
        #expect(rig.host.approvalAnswers.map(\.choice) == [.deny])
        #expect(told(rig).last?.contains("denied") == true)
    }

    @Test("Gemini answering the same words itself does not consume the answer")
    func geminisOwnReplyDoesNotConsumeIt() async {
        let rig = await awaiting()
        await hears(rig, "Approve")
        await says(rig, "Okay.")
        await rig.clock.advance(by: .milliseconds(1600))
        #expect(rig.host.approvalAnswers.map(\.choice) == [.once])
    }

    @Test("Gemini handing the word to Hermes after hearing it is the answer, not a request that interrupts the waiting turn")
    func handOffAfterTheTranscriptIsTheAnswer() async {
        let rig = await awaiting()
        await hears(rig, "Approve")
        await handOff(rig, id: "c2", "approve")
        await rig.clock.advance(by: .milliseconds(1600))
        #expect(rig.host.approvalAnswers.map(\.choice) == [.once])
        #expect(rig.host.submits.map(\.text) == ["Run ls"])
        #expect(rig.host.interruptCount == 0)
    }

    @Test("Gemini handing the word to Hermes before its transcript arrives is held until the words are judged")
    func handOffBeforeTheTranscriptIsTheAnswer() async {
        let rig = await awaiting()
        await handOff(rig, id: "c2", "approve")
        #expect(rig.host.interruptCount == 0)
        #expect(rig.host.submits.count == 1)
        await rig.clock.advance(by: .milliseconds(500))
        await hears(rig, "Approve")
        await rig.clock.advance(by: .milliseconds(1600))
        #expect(rig.host.approvalAnswers.map(\.choice) == [.once])
        #expect(rig.host.submits.map(\.text) == ["Run ls"])
        #expect(rig.host.interruptCount == 0)
    }

    @Test("a hand-off that is not the answer runs once the user's words are judged: it replaces the waiting turn")
    func otherHandOffRunsAfterTheJudgment() async {
        let rig = await awaiting()
        await handOff(rig, id: "c2", "list the files in the home folder instead")
        await hears(rig, "list the files in the home folder instead")
        await rig.clock.advance(by: .milliseconds(1600))
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(rig.host.submits.map(\.text) == ["Run ls", "list the files in the home folder instead"])
        #expect(rig.host.interruptCount == 1)
    }

    @Test("a hand-off with no words behind it runs after a while")
    func handOffWithoutWordsRuns() async {
        let rig = await awaiting()
        await handOff(rig, id: "c2", "Check the weather")
        await rig.clock.advance(by: .seconds(1))
        #expect(rig.host.submits.count == 1)
        await rig.clock.advance(by: .seconds(4))
        #expect(rig.host.submits.map(\.text) == ["Run ls", "Check the weather"])
        #expect(rig.host.approvalAnswers.isEmpty)
    }

    @Test("the word alone as a hand-off answers when Gemini never transcribes the user")
    func restatedWordAnswersWithoutATranscript() async {
        let rig = await awaiting()
        await handOff(rig, id: "c2", "yes")
        await rig.clock.advance(by: .seconds(5))
        #expect(rig.host.approvalAnswers.map(\.choice) == [.once])
        #expect(rig.host.submits.count == 1)
    }

    @Test("a sentence that contains yes never approves")
    func aSentenceNeverApproves() async {
        let rig = await awaiting()
        await hears(rig, "yes please run it")
        await rig.clock.advance(by: .milliseconds(1600))
        #expect(rig.host.approvalAnswers.isEmpty)
        #expect(rig.conversation.awaitsVoiceApproval)
    }

    @Test("a second approval is announced after the first was answered")
    func aSecondApprovalIsAnnounced() async {
        let rig = await awaiting()
        await answers(rig, "approve")
        rig.host.pendingInput = .approval
        rig.host.pendingApproval = VoiceApprovalPrompt(id: "a2", summary: "delete the folder logs")
        // (A second spoken question waits for the model's reply to the first to start, at most a few seconds.)
        await rig.clock.advance(by: .seconds(4))
        #expect(announcements(rig).count == 2)
        #expect(announcements(rig).last?.contains("delete the folder logs") == true)
        await answers(rig, "no")
        #expect(rig.host.approvalAnswers.map(\.requestID) == ["a1", "a2"])
    }

    @Test("a question that was not said yet when the user answered is never said")
    func aStaleQuestionIsDropped() async {
        let rig = await GeminiRig().started()
        await hears(rig, "Run ls")
        await handOff(rig, "Run ls")
        rig.host.isTurnRunning = true
        await rig.clock.advance(by: .milliseconds(1600))
        approvalPending(rig)
        // The user spoke a moment ago: the question waits for a quiet moment.
        await rig.clock.advance(by: .milliseconds(400))
        #expect(announcements(rig).isEmpty)
        await hears(rig, "approve")
        await rig.clock.advance(by: .milliseconds(1600))
        #expect(rig.host.approvalAnswers.map(\.choice) == [.once])
        await rig.clock.advance(by: .seconds(12))
        #expect(announcements(rig).isEmpty)
    }

    @Test("a question for an approval that was settled on the card is never said")
    func anApprovalSettledOnTheCardIsNotAsked() async {
        let rig = await GeminiRig().started()
        await hears(rig, "Run ls")
        approvalPending(rig)
        await rig.clock.advance(by: .milliseconds(400))
        rig.host.pendingInput = .none
        rig.host.pendingApproval = nil
        await rig.clock.advance(by: .seconds(12))
        #expect(announcements(rig).isEmpty)
        #expect(!rig.conversation.awaitsVoiceApproval)
    }
}
