import Foundation
import HermesChat
import HermesCore

/// Answering the agent's approval and clarify requests.
extension ChatViewModel {
    /// An answer given elsewhere (the Lock Screen, another client) sends this chat no event. Becoming active again, an
    /// open chat that still shows request cards asks the server what it still waits for (`session.resume`) and drops
    /// the cards that were answered meanwhile.
    func resyncRequests() async {
        guard hasLoadedHistory, !transcript.pendingRequests.isEmpty, let stored = storedSessionID else { return }
        _ = try? await resume(stored)
    }

    func answer(_ request: ApprovalRequest, choice: ApprovalChoice) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        // The call the card sits under now: it may finish before the answer's reply arrives.
        let toolID = presentation.gatedToolID(of: request.id)
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, choice: choice)
                let symbol = choice == .deny ? "xmark.circle" : "checkmark.circle"
                self?.finishAnswering(request.id, toolID: toolID, symbol: symbol, text: Self.summary(of: choice))
            } catch {
                self?.failAnswering(request.id, error)
            }
        }
    }

    func answer(_ request: ClarifyRequest, answers: [String: String]?) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        let toolID = presentation.gatedToolID(of: request.id)
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, answers: answers)
                let skipped = answers == nil
                self?.finishAnswering(
                    request.id, toolID: toolID, symbol: skipped ? "forward.circle" : "checkmark.circle",
                    text: skipped ? "Skipped" : "Answered"
                )
            } catch {
                self?.failAnswering(request.id, error)
            }
        }
    }

    private func finishAnswering(_ id: String, toolID: String?, symbol: String, text: String) {
        answeringRequestIDs.remove(id)
        context.awaitingInput.resolve(requestID: id)
        answered.append(AnsweredRequest(
            id: id, afterItemID: transcript.items.last?.id, symbol: symbol, text: text, toolID: toolID
        ))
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
