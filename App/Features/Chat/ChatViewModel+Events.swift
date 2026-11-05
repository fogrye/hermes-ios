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
            if !requestIDs.isEmpty || event.sessionID == nil || event.sessionID == runtime?.runtimeID {
                resolveApprovals(queueIDs: requestIDs)
            }
            return
        default:
            break
        }
        if holdDepth > 0 {
            // A resume/create is in flight: the runtime id may not be adopted yet. Replayed by `endHolding()`.
            if heldEvents.count < Self.heldEventLimit { heldEvents.append(event) }
            return
        }
        accept(event)
    }

    func receive(_ request: ServerRequest) {
        if holdDepth > 0 {
            heldRequests.append(request)
            return
        }
        accept(request)
    }

    /// Starts buffering gateway events and requests (the runtime id may not be known yet, or history is being replaced).
    func beginHolding() {
        holdDepth += 1
    }

    /// Stops buffering; once nothing else holds, what arrived meanwhile is applied in order.
    func endHolding() {
        holdDepth -= 1
        guard holdDepth == 0 else { return }
        let persisted = Set(transcript.items.map(\.id))
        let events = Self.droppingPersistedTurns(heldEvents, persistedIDs: persisted)
        let requests = heldRequests
        heldEvents = []
        heldRequests = []
        for event in events { accept(event) }
        for request in requests { accept(request) }
    }

    /// Held events can describe a turn that finished while the history was being fetched; that turn is already in the
    /// fetched history, and replaying it would leave a second live copy. Turn content up to the last completion whose
    /// persisted assistant row is in `persistedIDs` is dropped (titles, model info and the like are kept).
    nonisolated static func droppingPersistedTurns(_ events: [GatewayEvent], persistedIDs: Set<String>) -> [GatewayEvent] {
        let lastPersisted = events.lastIndex { event in
            guard case let .messageComplete(completion) = event.kind, let row = completion.finalAssistantRowID else { return false }
            return persistedIDs.contains("row-\(row)")
        }
        guard let lastPersisted else { return events }
        return events.enumerated().compactMap { index, event in
            index > lastPersisted || !isTurnContent(event.kind) ? event : nil
        }
    }

    nonisolated private static func isTurnContent(_ kind: GatewayEvent.Kind) -> Bool {
        switch kind {
        case .messageStart, .messageDelta, .messageInterim, .messageComplete, .reasoningDelta, .reasoningAvailable,
             .thinkingStatus, .toolGenerating, .toolStart, .toolProgress, .toolComplete, .statusUpdate, .error:
            true
        case .gatewayReady, .sessionTitle, .sessionInfo, .sessionsChanged, .requestCancelled, .approvalCancelled, .unknown:
            false
        }
    }

    private func accept(_ event: GatewayEvent) {
        guard let runtime, event.sessionID == runtime.runtimeID else { return }
        eventCount += 1
        pendingEvents.append(event)
        switch event.kind {
        case .messageDelta, .reasoningDelta, .thinkingStatus, .toolProgress:
            scheduleFlush()
        default:
            flush()
        }
    }

    private func accept(_ request: ServerRequest) {
        guard let runtime, request.sessionID == nil || request.sessionID == runtime.runtimeID else { return }
        transcript.receive(request)
        transcriptDidChange()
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
        for event in batch {
            switch event.kind {
            case let .sessionTitle(_, newTitle):
                let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { title = trimmed }
            case let .sessionInfo(newModel, _, _):
                if let newModel, !newModel.isEmpty { model = newModel }
            default:
                break
            }
            transcript.apply(event, at: date)
        }
        transcriptDidChange()
    }

    private func resolve(requestID: String) {
        heldRequests.removeAll { $0.id == requestID }
        guard transcript.pendingRequests.contains(where: { $0.id == requestID }) else { return }
        transcript.resolveRequest(id: requestID)
        transcriptDidChange()
    }

    /// `approval.cancelled` lists the approval queue's own ids; an empty list withdraws every pending approval.
    private func resolveApprovals(queueIDs: [String]) {
        func isCancelled(_ request: ServerRequest) -> Bool {
            guard case let .approval(approval) = request else { return false }
            return queueIDs.isEmpty || queueIDs.contains(approval.id) || approval.approvalRequestID.map(queueIDs.contains) == true
        }
        heldRequests.removeAll(where: isCancelled)
        let doomed = transcript.pendingRequests.filter(isCancelled).map(\.id)
        guard !doomed.isEmpty else { return }
        doomed.forEach { transcript.resolveRequest(id: $0) }
        transcriptDidChange()
    }
}
