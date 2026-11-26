import Foundation
import HermesChat
import HermesCore

/// Answering the agent's approval and clarify requests.
extension ChatViewModel {
    /// An answer given elsewhere (the Lock Screen, another client) sends this chat no event: the server settles the request
    /// without a `request.cancel`. Two things tell, and both ask the server what it still waits for (`session.resume`) and drop
    /// the cards it no longer waits for: becoming active again, and a turn that moves on (a tool finishes, the reply streams,
    /// the turn ends, the store changes) while a card is open. What the turn does after the card is what answered it.
    /// `announcing` leaves "Answered on another device" where a card was.
    func resyncRequests(announcing: Bool = false) async {
        let open = transcript.pendingRequests.filter(\.isReportedAsWaiting)
        guard hasLoadedHistory, !open.isEmpty, let stored = storedSessionID else { return }
        let tools = Dictionary(open.map { ($0.id, presentation.gatedToolID(of: $0.id)) }, uniquingKeysWith: { first, _ in first })
        // A request that arrives while the server answers must not be dropped by the answer that was made before it.
        beginHolding()
        _ = try? await resume(stored)
        endHolding()
        guard announcing else { return }
        let remaining = Set(transcript.pendingRequests.map(\.id))
        var noted = false
        for request in open where !remaining.contains(request.id) && !answered.contains(where: { $0.id == request.id }) {
            answered.append(AnsweredRequest(
                id: request.id, afterItemID: transcript.items.last?.id, symbol: "checkmark.circle",
                text: Self.answeredElsewhere, toolID: tools[request.id].flatMap { $0 }
            ))
            noted = true
        }
        if noted { transcriptDidChange() }
    }

    nonisolated static let answeredElsewhere = "Answered on another device"

    /// The turn moved on or the store changed while a card is open: it may have been answered elsewhere. One look at a time,
    /// and the next no sooner than `requestLookGap` after.
    func requestsMayBeAnswered() {
        guard transcript.pendingRequests.contains(where: \.isReportedAsWaiting) else { return }
        if requestLook.task != nil {
            requestLook.again = true
            return
        }
        requestLook.task = Task { [weak self, sleep] in
            await self?.resyncRequests(announcing: true)
            try? await sleep(Self.requestLookGap)
            guard let self else { return }
            requestLook.task = nil
            if requestLook.again {
                requestLook.again = false
                requestsMayBeAnswered()
            }
        }
    }

    nonisolated static let requestLookGap: Duration = .seconds(2)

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

/// What a chat keeps while it looks for the cards that were answered elsewhere (`requestsMayBeAnswered`).
struct RequestLook {
    var task: Task<Void, Never>?
    var again = false
}

extension GatewayEvent.Kind {
    /// The session did something a turn blocked on an open request cannot do: another client answered it.
    var movesTurnPastRequest: Bool {
        switch self {
        case .toolStart, .toolComplete, .messageDelta, .messageInterim, .messageComplete, .reasoningDelta, .error: true
        case let .sessionInfo(_, _, running, _, _, _): running == false
        default: false
        }
    }
}
