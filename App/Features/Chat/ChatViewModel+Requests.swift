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

    /// Approves or skips rows of the open connection operation, or ends it. The card stays: the server answers with a
    /// `connection.update` frame that moves the row, and its settlement removes the card (`accept(_ request:)`).
    func answer(_ request: ConnectionRequest, with answer: ConnectionAnswer) {
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, with: answer)
            } catch {
                self?.errorMessage = ErrorText.describe(error)
            }
        }
    }

    /// A masked or typed input. The value only travels in the reply: the note that stays says "Sent", never what was typed.
    func answer(_ request: InputRequest, value: String) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        let toolID = presentation.gatedToolID(of: request.id)
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, value: value)
                let skipped = value.isEmpty
                self?.finishAnswering(
                    request.id, toolID: toolID, symbol: skipped ? "forward.circle" : "lock.circle", text: skipped ? "Skipped" : "Sent"
                )
            } catch {
                self?.failAnswering(request.id, error)
            }
        }
    }

    func answer(_ request: OtherRequest, value: String?) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        let toolID = presentation.gatedToolID(of: request.id)
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, value: value)
                let skipped = value == nil
                self?.finishAnswering(
                    request.id,
                    toolID: toolID,
                    symbol: skipped ? "forward.circle" : "checkmark.circle",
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
