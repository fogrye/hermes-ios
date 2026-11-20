import Foundation
import HermesCore

/// Answers an approval or a question from a notification's button, with the app in the background (the system launches it
/// for the action). There is no REST route for an answer: the same gateway socket the chats use carries it, so the answerer
/// does what the Lock Screen's buttons do (`LiveActivityCoordinator.answer`): open the socket, `session.resume` to read the
/// requests the server still holds for that chat, and reply to the one that was asked about.
///
/// It never answers a request the server no longer lists ("already answered"), never guesses between several open requests
/// of one chat (the app shows them), and never allows a command from a notification that `LockScreenApprovalPolicy` would
/// keep for the app: that answer needs the card.
@MainActor
final class NotificationAnswerer {
    enum Outcome: Equatable {
        case answered
        /// The server holds no such request any more (answered elsewhere, or the turn ended).
        case alreadyAnswered
        /// The answer needs the app (a command the policy keeps for the card, several open requests, a question with parts).
        case needsApp(String)
        /// The server could not be reached.
        case unavailable
    }

    private let gateway: any GatewayServicing
    private let sleep: Sleep
    /// The agent a chat belongs to when the push did not say (`""` / `nil`: the default agent).
    var profileOf: (String) async -> String? = { _ in nil }
    /// A request was answered: the chat stops waiting at once (`AwaitingInput.answered`).
    var onAnswered: ((_ requestID: String, _ storedID: String) -> Void)?

    init(gateway: any GatewayServicing, sleep: @escaping Sleep = Sleeper.real) {
        self.gateway = gateway
        self.sleep = sleep
    }

    func answer(_ command: NotificationCommand, payload: NotificationPayload) async -> Outcome {
        guard command.answersInBackground, let stored = payload.session else { return .needsApp("Tap to open the chat.") }
        await gateway.reconnectNow()
        guard await waitConnected(timeout: .seconds(15)) else { return .unavailable }
        let profile: String?
        if ProfileScope.normalized(payload.profile) == nil {
            profile = ProfileScope.normalized(await profileOf(stored))
        } else {
            profile = ProfileScope.normalized(payload.profile)
        }
        let live: LiveSession
        do {
            live = try await gateway.resumeSession(storedID: stored, profile: profile)
        } catch {
            return .unavailable
        }
        switch command {
        case .allowOnce, .deny: return await answerApproval(command, live: live, stored: stored)
        case .choice, .reply: return await answerQuestion(command, live: live, stored: stored)
        case .open, .dismiss: return .needsApp("Tap to open the chat.")
        }
    }

    private func answerApproval(_ command: NotificationCommand, live: LiveSession, stored: String) async -> Outcome {
        let approvals = live.openRequests.compactMap { request -> ApprovalRequest? in
            if case let .approval(approval) = request { approval } else { nil }
        }
        guard let approval = approvals.first else { return .alreadyAnswered }
        guard approvals.count == 1 else { return .needsApp("This chat has more than one approval waiting.") }
        let choice: ApprovalChoice = command == .allowOnce ? .once : .deny
        guard approval.choices.contains(choice) else { return .needsApp("Open the chat to answer.") }
        if choice == .once, !LockScreenApprovalPolicy.verdict(for: approval).canAnswerHere {
            return .needsApp("This command has to be allowed in the app.")
        }
        do {
            try await gateway.answer(approval, choice: choice)
        } catch {
            return .unavailable
        }
        onAnswered?(approval.id, stored)
        return .answered
    }

    private func answerQuestion(_ command: NotificationCommand, live: LiveSession, stored: String) async -> Outcome {
        let questions = live.openRequests.compactMap { request -> ClarifyRequest? in
            if case let .clarify(clarify) = request { clarify } else { nil }
        }
        guard let request = questions.first else { return .alreadyAnswered }
        guard questions.count == 1, request.questions.count == 1, let question = request.questions.first, !question.multiSelect else {
            return .needsApp("Open the chat to answer.")
        }
        let answer: String
        switch command {
        case let .choice(index):
            guard question.choices.indices.contains(index) else { return .needsApp("Open the chat to answer.") }
            answer = question.choices[index]
        case let .reply(text):
            answer = text
        default:
            return .needsApp("Open the chat to answer.")
        }
        do {
            try await gateway.answer(request, answers: [question.id: answer])
        } catch {
            return .unavailable
        }
        onAnswered?(request.id, stored)
        return .answered
    }

    private func waitConnected(timeout: Duration) async -> Bool {
        let gateway = gateway
        let sleep = sleep
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await state in gateway.connectionStates() where state == .connected { return true }
                return false
            }
            group.addTask {
                try? await sleep(timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}
