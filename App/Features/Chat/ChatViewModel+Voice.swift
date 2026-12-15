import Foundation
import HermesChat
import HermesCore
import HermesVoice

/// A voice message the chat could not deliver (the text is the reason the row shows).
struct VoiceSubmitError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// The chat side of a voice conversation (`VoiceChatController` forwards `VoiceTurnHosting` here).
extension ChatViewModel {
    /// A turn is running or about to: a reply is on its way, a message is being delivered or waits in the outbox.
    var voiceIsTurnRunning: Bool {
        transcript.isRunning || awaitsStartedTurn || controls.books.pendingDeliveries > 0 || !outbox.isEmpty
    }

    var voiceIsConnected: Bool {
        if isReconnecting { return false }
        if case .failed = connection { return false }
        return true
    }

    /// What the chat waits for from the user. A request that is being answered no longer counts: the answer is on its way.
    var voicePendingInput: VoicePendingInput {
        let pending = transcript.pendingRequests.filter { !answeringRequestIDs.contains($0.id) }
        if pending.isEmpty { return .none }
        return pending.count == 1 && singleClarifyQuestion != nil ? .question : .approval
    }

    /// The first approval card waiting for an answer.
    var voicePendingApproval: VoiceApprovalPrompt? {
        for case let .approval(request) in transcript.pendingRequests where !answeringRequestIDs.contains(request.id) {
            return VoiceApprovalPrompt(id: request.id, summary: PromptCopy.spokenSummary(of: request), choices: request.choices)
        }
        return nil
    }

    /// An approval answered by voice goes the way the card's buttons go (`answer(_:choice:)`).
    func voiceAnswerApproval(_ choice: ApprovalChoice, requestID: String) -> Bool {
        guard !answeringRequestIDs.contains(requestID),
              let pending = transcript.pendingRequests.first(where: { $0.id == requestID }),
              case let .approval(request) = pending
        else { return false }
        answer(request, choice: choice)
        return true
    }

    /// The assistant text of the turn in front: every reply item after the newest user row.
    func voiceReplySegments() -> [VoiceReplySegment] {
        let items = transcript.items
        let start = items.lastIndex { if case .user = $0 { true } else { false } }.map { $0 + 1 } ?? 0
        var segments: [VoiceReplySegment] = []
        for case let .assistant(message) in items[start...] {
            segments.append(VoiceReplySegment(id: message.id, text: message.text, isStreaming: message.isStreaming))
        }
        return segments
    }

    func voiceActiveToolLabel() -> String? {
        if case let .tool(tool)? = transcript.items.last, tool.status == .running { return tool.name }
        return nil
    }

    /// What was said so far, for a live engine to start from.
    func voiceSeedHistory() -> [VoiceLiveHistoryMessage] {
        var messages: [VoiceLiveHistoryMessage] = []
        for item in transcript.items {
            switch item {
            case let .user(message): messages.append(VoiceLiveHistoryMessage(role: .user, text: message.text))
            case let .assistant(message): messages.append(VoiceLiveHistoryMessage(role: .assistant, text: message.text))
            default: break
            }
        }
        return LiveVoiceProtocol.toLiveHistory(messages)
    }

    /// A spoken message: it answers the single open question, or goes out as a new user row. Throws when delivery fails.
    func voiceSubmit(_ text: String, origin: PromptOrigin) async throws {
        if voicePendingInput == .question, let (request, question) = singleClarifyQuestion {
            answer(request, answers: [question.id: text])
            return
        }
        controls.isQueuePaused = false
        let id = Self.newLocalID()
        show(OutgoingMessage(localID: id, text: text, attachments: [], origin: origin))
        await deliveryChain?.value
        if case let .failed(reason)? = userMessage(id: id)?.delivery { throw VoiceSubmitError(reason: reason) }
    }

    /// Stops the running turn without pausing the queue (the user is talking over it, not stopping the chat).
    func voiceInterrupt() async {
        guard runtime != nil || storedSessionID != nil || creationTask != nil else { return }
        guard let live = try? await ensureSession() else { return }
        try? await gateway.interrupt(runtimeID: live.runtimeID)
    }

    /// Words that could not go out yet wait in the message field.
    func voicePark(_ text: String) {
        composer.draft = composer.draft.isEmpty ? text : composer.draft + " " + text
    }

    // MARK: Slash command

    /// `/voice`, `/voice off`, `/voice status`.
    func runVoiceCommand(argument: String) async {
        guard voice.isAvailable else {
            controls.notice = "Voice mode isn't available with this server."
            return
        }
        switch argument.lowercased() {
        case "off": await voice.endAndWait()
        case "status":
            controls.commandOutput = CommandOutput(title: "/voice", text: voice.isActive ? "Voice mode is on." : "Voice mode is off.")
        default: voice.start()
        }
    }
}
