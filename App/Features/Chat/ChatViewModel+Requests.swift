import Foundation
import HermesChat
import HermesCore

/// Answering the agent's approval and clarify requests.
extension ChatViewModel {
    func answer(_ request: ApprovalRequest, choice: ApprovalChoice) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, choice: choice)
                let symbol = choice == .deny ? "xmark.circle" : "checkmark.circle"
                self?.finishAnswering(request.id, symbol: symbol, text: Self.summary(of: choice))
            } catch {
                self?.failAnswering(request.id, error)
            }
        }
    }

    func answer(_ request: ClarifyRequest, answers: [String: String]?) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, answers: answers)
                let skipped = answers == nil
                self?.finishAnswering(
                    request.id, symbol: skipped ? "forward.circle" : "checkmark.circle", text: skipped ? "Skipped" : "Answered"
                )
            } catch {
                self?.failAnswering(request.id, error)
            }
        }
    }

    private func finishAnswering(_ id: String, symbol: String, text: String) {
        answeringRequestIDs.remove(id)
        context.awaitingInput.resolve(requestID: id)
        answered.append(AnsweredRequest(id: id, afterItemID: transcript.items.last?.id, symbol: symbol, text: text))
        updateTranscript { $0.resolveRequest(id: id) }
        transcriptDidChange()
    }

    private func failAnswering(_ id: String, _ error: any Error) {
        answeringRequestIDs.remove(id)
        errorMessage = ErrorText.describe(error)
    }

    nonisolated static func summary(of choice: ApprovalChoice) -> String {
        switch choice {
        case .once: "Allowed once"
        case .session: "Allowed for this session"
        case .always: "Always allowed"
        case .deny: "Denied"
        }
    }
}
