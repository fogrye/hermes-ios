import Foundation
import HermesCore
import Testing
@testable import Hermes

@Suite("Notification answers")
@MainActor
struct NotificationAnswererTests {
    private let payload = NotificationPayload(
        event: .needsInput, session: "stored1", profile: "atlas", server: "srv-1", url: nil, kind: "approval"
    )

    private func approval(
        command: String = "chmod o+w notes.txt",
        reason: String = "world/other-writable permissions",
        id: String = "srq-1",
        choices: [ApprovalChoice] = [.once, .session, .always, .deny]
    ) -> ServerRequest {
        .approval(ApprovalRequest(id: id, sessionID: "rt1", command: command, description: reason, choices: choices, toolName: "terminal"))
    }

    private func question(
        id: String = "srq-2", choices: [String] = ["red", "blue", "green"], parts: Int = 1, multiSelect: Bool = false
    ) -> ServerRequest {
        .clarify(ClarifyRequest(id: id, sessionID: "rt1", questions: (0..<parts).map {
            ClarifyQuestion(id: "q\($0)", question: "Which colour?", choices: choices, multiSelect: multiSelect)
        }))
    }

    private func make(open: [ServerRequest], resumeError: (any Error)? = nil) -> (NotificationAnswerer, FakeGateway) {
        let gateway = FakeGateway()
        gateway.update {
            $0.resumeOpenRequests = open
            $0.resumeError = resumeError
        }
        let answerer = NotificationAnswerer(gateway: gateway, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        return (answerer, gateway)
    }

    // MARK: Approvals

    @Test func allowOnceAnswersTheOpenApprovalAfterReadingItBackFromTheServer() async {
        let (answerer, gateway) = make(open: [approval()])
        var answered: [(String, String)] = []
        answerer.onAnswered = { answered.append(($0, $1)) }
        let outcome = await answerer.answer(.allowOnce, payload: payload)
        #expect(outcome == .answered)
        #expect(gateway.calls.contains("reconnectNow") && gateway.calls.contains("resume(stored1)"))
        #expect(gateway.state.withLock { $0.approvalAnswers.map { "\($0.id):\($0.choice.rawValue)" } } == ["srq-1:once"])
        #expect(answered.count == 1 && answered[0].0 == "srq-1" && answered[0].1 == "stored1")
    }

    @Test func denyAnswersAnyApproval() async {
        let (answerer, gateway) = make(open: [approval(command: "rm -rf /tmp/build", reason: "delete in root path")])
        #expect(await answerer.answer(.deny, payload: payload) == .answered)
        #expect(gateway.state.withLock { $0.approvalAnswers.map(\.choice) } == [.deny])
    }

    @Test func aCommandThePolicyKeepsForTheAppIsNeverAllowedFromANotification() async {
        let (answerer, gateway) = make(open: [approval(command: "rm -rf /tmp/build", reason: "delete in root path")])
        let outcome = await answerer.answer(.allowOnce, payload: payload)
        #expect(outcome == .needsApp("This command has to be allowed in the app."))
        #expect(gateway.state.withLock { $0.approvalAnswers.isEmpty })
    }

    @Test func aRequestTheServerNoLongerListsIsAlreadyAnswered() async {
        let (answerer, gateway) = make(open: [])
        #expect(await answerer.answer(.allowOnce, payload: payload) == .alreadyAnswered)
        #expect(gateway.state.withLock { $0.approvalAnswers.isEmpty })
    }

    @Test func severalOpenApprovalsAreNotGuessedBetween() async {
        let (answerer, gateway) = make(open: [approval(id: "srq-1"), approval(id: "srq-3")])
        let outcome = await answerer.answer(.deny, payload: payload)
        #expect(outcome == .needsApp("This chat has more than one approval waiting."))
        #expect(gateway.state.withLock { $0.approvalAnswers.isEmpty })
    }

    @Test func anApprovalThatOffersNoSingleAnswerGoesToTheApp() async {
        let (answerer, _) = make(open: [approval(choices: [.session, .always])])
        #expect(await answerer.answer(.allowOnce, payload: payload) == .needsApp("Open the chat to answer."))
    }

    @Test func aQuestionIsNotAnswerableWithAnApprovalButton() async {
        let (answerer, gateway) = make(open: [question()])
        #expect(await answerer.answer(.allowOnce, payload: payload) == .alreadyAnswered, "no approval waits, so nothing is allowed")
        #expect(gateway.state.withLock { $0.approvalAnswers.isEmpty && $0.clarifyAnswers.isEmpty })
    }

    // MARK: Questions

    @Test func aQuickChoiceAnswersWithTheTextOfThatChoiceFromTheOpenRequest() async {
        let (answerer, gateway) = make(open: [question()])
        #expect(await answerer.answer(.choice(1), payload: payload) == .answered)
        let answers = gateway.state.withLock { $0.clarifyAnswers }
        #expect(answers.count == 1 && answers[0].id == "srq-2" && answers[0].answers == ["q0": "blue"])
    }

    @Test func aTypedReplyAnswersTheQuestion() async {
        let (answerer, gateway) = make(open: [question(choices: [])])
        #expect(await answerer.answer(.reply("teal, please"), payload: payload) == .answered)
        #expect(gateway.state.withLock { $0.clarifyAnswers.first?.answers } == ["q0": "teal, please"])
    }

    @Test func aChoiceThatIsNotThereGoesToTheApp() async {
        let (answerer, gateway) = make(open: [question(choices: ["red", "blue"])])
        #expect(await answerer.answer(.choice(3), payload: payload) == .needsApp("Open the chat to answer."))
        #expect(gateway.state.withLock { $0.clarifyAnswers.isEmpty })
    }

    @Test(arguments: [
        (2, false),
        (1, true),
    ])
    func aQuestionWithPartsOrSeveralChoicesPerPartGoesToTheApp(parts: Int, multiSelect: Bool) async {
        let (answerer, gateway) = make(open: [question(parts: parts, multiSelect: multiSelect)])
        #expect(await answerer.answer(.choice(0), payload: payload) == .needsApp("Open the chat to answer."))
        #expect(gateway.state.withLock { $0.clarifyAnswers.isEmpty })
    }

    @Test func aQuestionAnsweredElsewhereIsAlreadyAnswered() async {
        let (answerer, _) = make(open: [])
        #expect(await answerer.answer(.choice(0), payload: payload) == .alreadyAnswered)
        #expect(await answerer.answer(.reply("x"), payload: payload) == .alreadyAnswered)
    }

    // MARK: The way there

    @Test func anUnreachableServerIsReportedNotAnswered() async {
        let (answerer, gateway) = make(open: [approval()], resumeError: GatewayError.notConnected)
        #expect(await answerer.answer(.deny, payload: payload) == .unavailable)
        #expect(gateway.state.withLock { $0.approvalAnswers.isEmpty })
    }

    @Test func aGatewayThatNeverConnectsGivesUpAfterTheTimeout() async {
        let gateway = FakeGateway()
        gateway.setConnectionState(.disconnected)
        let answerer = NotificationAnswerer(gateway: gateway, sleep: { _ in })
        #expect(await answerer.answer(.deny, payload: payload) == .unavailable)
        #expect(!gateway.calls.contains("resume(stored1)"))
    }

    @Test func theAgentIsLearnedFromTheChatWhenThePushNamedNone() async {
        let (answerer, gateway) = make(open: [approval()])
        var asked: [String] = []
        answerer.profileOf = { asked.append($0); return "scout" }
        var bare = payload
        bare.profile = nil
        #expect(await answerer.answer(.deny, payload: bare) == .answered)
        #expect(asked == ["stored1"] && gateway.calls.contains("resume(stored1)"))
    }

    @Test func aTapOrADismissalAnswersNothing() async {
        let (answerer, gateway) = make(open: [approval()])
        #expect(await answerer.answer(.open, payload: payload) == .needsApp("Tap to open the chat."))
        #expect(await answerer.answer(.dismiss, payload: payload) == .needsApp("Tap to open the chat."))
        #expect(!gateway.calls.contains("reconnectNow"))
    }

    @Test func aNotificationWithoutAChatCannotBeAnswered() async {
        let (answerer, gateway) = make(open: [approval()])
        var jobOnly = payload
        jobOnly.session = nil
        #expect(await answerer.answer(.deny, payload: jobOnly) == .needsApp("Tap to open the chat."))
        #expect(!gateway.calls.contains("reconnectNow"))
    }
}
