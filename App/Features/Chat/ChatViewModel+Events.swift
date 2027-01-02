import Foundation
import HermesChat
import HermesCore

/// Gateway events and server requests: holding while the session is attached, coalescing, applying.
extension ChatViewModel {
    func receive(_ event: GatewayEvent) {
        switch event.kind {
        case let .requestCancelled(requestID):
            resolve(requestID: requestID)
            return
        case let .approvalCancelled(requestIDs):
            // Named queue ids are unique; "everything" only applies to this session's approvals.
            resolveApprovals(queueIDs: requestIDs, sessionID: event.sessionID)
            return
        case .sessionsChanged:
            // Session-less (`session_id` is empty): it never reaches `accept`. Other clients may have written to this chat, and a
            // steer the turn took in is stored now.
            steersMayBeStored()
            sessionsChanged()
            requestsMayBeAnswered()
            return
        default:
            break
        }
        // While a resume/create is in flight the runtime id may not be adopted yet: replayed by `endHolding()`.
        if !attachBuffer.offer(event) { accept(event) }
    }

    func receive(_ request: ServerRequest) {
        if !attachBuffer.offer(request) { accept(request) }
    }

    /// Starts buffering gateway events and requests (the runtime id may not be known yet, or history is being replaced).
    func beginHolding() {
        attachBuffer.hold()
    }

    /// Stops buffering; once nothing else holds, what arrived meanwhile is applied in order.
    func endHolding() {
        guard let held = attachBuffer.release(persistedIDs: { Set(transcript.items.map(\.id)) }) else { return }
        for event in held.events { accept(event) }
        for request in held.requests { accept(request) }
    }

    private func accept(_ event: GatewayEvent) {
        guard let runtime, event.sessionID == runtime.runtimeID else { return }
        if event.kind.changesTranscript { eventCount += 1 }
        pendingEvents.append(event)
        switch event.kind {
        case .messageDelta, .reasoningDelta, .thinkingStatus, .toolProgress, .subagent:
            scheduleFlush()
        default:
            flush()
        }
    }

    private func accept(_ request: ServerRequest) {
        guard let runtime, request.sessionID == nil || request.sessionID == runtime.runtimeID else { return }
        noteSettledConnection(request)
        updateTranscript { $0.receive(request) }
        transcriptDidChange()
    }

    /// The connection operation settled while its card was open: what came of each row stays as a one-line note in its place
    /// (the answer of a card does not remove it, the server's last frame does).
    private func noteSettledConnection(_ request: ServerRequest) {
        guard case let .connection(frame) = request, frame.isSettled,
              case let .connection(open)? = transcript.pendingRequests.first(where: { $0.id == frame.id }) else { return }
        let final = open.updated(by: frame) ?? frame
        let summary = PromptCopy.settledSummary(of: final)
        answered.append(AnsweredRequest(
            id: open.id, afterItemID: transcript.items.last?.id, symbol: summary.symbol, text: summary.text,
            toolID: presentation.gatedToolID(of: open.id)
        ))
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self, sleep, coalescingInterval] in
            try? await sleep(coalescingInterval)
            self?.flush()
        }
    }

    /// Applies buffered events in one synchronous pass so SwiftUI renders once per batch.
    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingEvents.isEmpty else { return }
        let batch = pendingEvents
        pendingEvents.removeAll(keepingCapacity: true)
        let date = now()
        var turnEnd: SteerSettle.TurnEnd?
        var toolFinished = false
        var modelResumed = false
        var turnStarted = false
        var turnMovedOn = false
        var sessionInfoWithoutWindow = false
        for event in batch {
            if event.kind.movesTurnPastRequest { turnMovedOn = true }
            if let usage = event.usage { controls.apply(usage: usage) }
            switch event.kind {
            case let .sessionTitle(_, newTitle):
                let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { title = trimmed }
            case let .sessionInfo(newModel, provider, _, reasoningEffort, fast, _):
                modelControls.adopt(model: newModel, provider: provider, reasoningEffort: reasoningEffort, fast: fast)
                // The server builds a resumed session's agent after it answered the resume: the window the attach asked for
                // was zero then, and `session.info` (sent when the agent is ready) carries no window before a turn ran.
                if controls.meter == nil { sessionInfoWithoutWindow = true }
            case let .sideComplete(completion):
                receiveSideCompletion(completion, at: date)
            case let .subagent(update):
                controls.agents.apply(update, afterItemID: transcript.items.last?.id, at: date)
            case let .sessionControl(control):
                controls.goal = control.goal
            case .messageStart:
                turnStarted = true
                modelControls.turnStarted()
            case let .messageComplete(completion):
                turnEnd = completion.status == .interrupted ? .interrupted : .completed
                modelControls.turnEnded()
            case .toolComplete:
                toolFinished = true
            case .toolGenerating, .messageInterim:
                modelResumed = true
            default:
                break
            }
            updateTranscript { $0.apply(event, at: date) }
        }
        transcriptDidChange()
        if turnMovedOn { requestsMayBeAnswered() }
        noteSteerSignals(toolFinished: toolFinished, modelResumed: modelResumed, turnEnd: turnEnd)
        // A turn this device did not send brings a user message the events do not carry.
        if turnStarted { noteTurnStarted() }
        // The turn changed the context window: ask the server for the new split.
        if turnEnd != nil {
            Task { await refreshMeter() }
            publishLastMessage()
            turnEndedForOtherClients()
        } else if sessionInfoWithoutWindow, controls.meter == nil {
            Task { await refreshMeter() }
        }
    }

    /// The turn is over: its last message is what this chat's row in the list quotes (and keeps between launches).
    private func publishLastMessage() {
        guard let stored = storedSessionID else { return }
        let key = SessionKey(id: stored, profile: target.profile)
        context.transcripts.noteLastMessage(ChatPreview.lastMessage(in: transcript.items), for: key)
    }

    private func resolve(requestID: String) {
        attachBuffer.discardRequests { $0.id == requestID }
        guard transcript.pendingRequests.contains(where: { $0.id == requestID }) else { return }
        updateTranscript { $0.resolveRequest(id: requestID) }
        transcriptDidChange()
    }

    /// `approval.cancelled` lists the approval queue's own ids; an empty list withdraws every pending approval of the event's
    /// session (held ones too: the runtime id may not be adopted yet, and a withdrawal must not outrun the replay).
    private func resolveApprovals(queueIDs: [String], sessionID: String?) {
        let isWithdrawn = { (request: ServerRequest) in request.isWithdrawn(byQueueIDs: queueIDs, sessionID: sessionID) }
        attachBuffer.discardRequests(where: isWithdrawn)
        let doomed = transcript.pendingRequests.filter(isWithdrawn).map(\.id)
        guard !doomed.isEmpty else { return }
        updateTranscript { transcript in doomed.forEach { transcript.resolveRequest(id: $0) } }
        transcriptDidChange()
    }
}
