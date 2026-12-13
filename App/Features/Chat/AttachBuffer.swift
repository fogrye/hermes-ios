import HermesChat
import HermesCore

/// What arrives while a session is being attached (a resume or create is in flight, the history is being replaced) and
/// cannot be applied yet: the runtime id may not be adopted, and events must not run ahead of the history they extend.
/// Holds nest; once the last one is released, the buffered events and requests are replayed in order.
nonisolated struct AttachBuffer {
    /// More events than this while holding are dropped (a resume that never answers must not grow without bound).
    static let eventLimit = 5_000

    /// A message whose submit succeeded while the history was being fetched: the fetch may predate it on the server.
    struct SentMessage {
        var message: UserMessage
        var rowID: Int?
    }

    private var depth = 0
    private(set) var events: [GatewayEvent] = []
    private(set) var requests: [ServerRequest] = []
    var sent: [SentMessage] = []

    var isHolding: Bool { depth > 0 }

    mutating func hold() {
        depth += 1
    }

    /// Buffers `event` while holding; `false` when nothing holds (the caller applies it).
    mutating func offer(_ event: GatewayEvent) -> Bool {
        guard isHolding else { return false }
        if events.count < Self.eventLimit { events.append(event) }
        return true
    }

    mutating func offer(_ request: ServerRequest) -> Bool {
        guard isHolding else { return false }
        requests.append(request)
        return true
    }

    /// A withdrawn request must not come back when the held ones are replayed.
    mutating func discardRequests(where isDoomed: (ServerRequest) -> Bool) {
        requests.removeAll(where: isDoomed)
    }

    /// Releases one hold. Once nothing holds, returns what was buffered meanwhile (events of a turn already in
    /// `persistedIDs` dropped, see `droppingPersistedTurns`), and `nil` while an outer hold remains.
    mutating func release(persistedIDs: () -> Set<String>) -> (events: [GatewayEvent], requests: [ServerRequest])? {
        depth -= 1
        guard depth == 0 else { return nil }
        defer {
            events = []
            requests = []
        }
        return (Self.droppingPersistedTurns(events, persistedIDs: persistedIDs()), requests)
    }

    /// Held events can describe a turn that finished while the history was being fetched; that turn is already in the
    /// fetched history, and replaying it would leave a second live copy. Turn content up to the last completion whose
    /// persisted assistant row is in `persistedIDs` is dropped (titles, model info and the like are kept).
    static func droppingPersistedTurns(_ events: [GatewayEvent], persistedIDs: Set<String>) -> [GatewayEvent] {
        let lastPersisted = events.lastIndex { event in
            guard case let .messageComplete(completion) = event.kind, let row = completion.finalAssistantRowID else { return false }
            return persistedIDs.contains("row-\(row)")
        }
        guard let lastPersisted else { return events }
        return events.enumerated().compactMap { index, event in
            index > lastPersisted || !isTurnContent(event.kind) ? event : nil
        }
    }

    private static func isTurnContent(_ kind: GatewayEvent.Kind) -> Bool {
        switch kind {
        case .messageStart, .messageDelta, .messageInterim, .messageComplete, .reasoningDelta, .reasoningAvailable,
             .thinkingStatus, .toolGenerating, .toolStart, .toolProgress, .toolComplete, .statusUpdate, .error:
            true
        case .gatewayReady, .sessionTitle, .sessionInfo, .sessionsChanged, .cronChanged, .requestCancelled, .approvalCancelled,
             .sideComplete, .sessionControl, .subagent, .unknown:
            false
        }
    }
}
