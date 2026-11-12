import Foundation
import HermesChat
import HermesCore

/// What a chat keeps while steers wait for the running turn to take them (`ChatViewModel+Steering`).
struct SteerSettle {
    enum TurnEnd: Equatable {
        case completed
        case interrupted
    }

    /// The one read of the stored rows that runs; a request that comes in meanwhile is answered by a second read after it.
    var task: Task<Void, Never>?
    var again = false
    /// A read that waits for the gateway to have stored what a finished tool call let the turn take in.
    var soon: Task<Void, Never>?
    /// The turn ended: what the last read did not settle is final.
    var turnEnd: TurnEnd?
}

/// Steering a running turn (`session.steer`).
///
/// The gateway answers `queued` when it holds the text for the turn's next boundary, and sends **no event** when the turn takes
/// it in: the text is stored as its own user row (`display_kind` `steer`) at that moment, before the next model call, and the
/// next events (`tool.start`, `tool.generating`, deltas) come from that call. So the message is `.steering` from the answer on,
/// and the stored rows say when it is `.steered`: they are read when a tool call finished (after a moment), when the next call
/// begins, when `sessions.changed` says the store moved, and when the turn ends. A turn that ends without taking it either runs it
/// as the next turn (the gateway queues what is left over) or was stopped, which drops it (`ChatTranscript.finalizeSteers`).
extension ChatViewModel {
    /// What a tool call finishing means for a steer: the turn takes it in right after the call's batch, and stores the row.
    nonisolated static let steerReadDelay: Duration = .milliseconds(800)

    // MARK: Signals

    /// Events of a flushed batch that say a pending steer may have been taken in (or that its turn is over).
    func noteSteerSignals(toolFinished: Bool, modelResumed: Bool, turnEnd: SteerSettle.TurnEnd?) {
        guard transcript.hasSteeringMessage else { return }
        if let turnEnd {
            steerSettle.turnEnd = turnEnd
            readSteers()
        } else if modelResumed {
            readSteers()
        } else if toolFinished {
            readSteersSoon()
        }
    }

    /// `sessions.changed`: the store moved, which is what taking a steer in does.
    func steersMayBeStored() {
        guard transcript.hasSteeringMessage else { return }
        readSteers()
    }

    private func readSteersSoon() {
        guard steerSettle.soon == nil else { return }
        steerSettle.soon = Task { [weak self, sleep] in
            try? await sleep(Self.steerReadDelay)
            guard !Task.isCancelled, let self else { return }
            steerSettle.soon = nil
            readSteers()
        }
    }

    // MARK: Reading

    /// Reads the newest stored rows and settles the steers they show as taken in. One read at a time; a request that arrives
    /// during one is answered by a second read after it, and the end of the turn finalizes what is still pending.
    func readSteers() {
        steerSettle.soon?.cancel()
        steerSettle.soon = nil
        if steerSettle.task != nil {
            steerSettle.again = true
            return
        }
        steerSettle.task = Task { [weak self] in
            guard let self else { return }
            repeat {
                steerSettle.again = false
                if transcript.hasSteeringMessage { await settleSteersFromStore() }
            } while steerSettle.again && !Task.isCancelled
            steerSettle.task = nil
            guard !Task.isCancelled, let end = steerSettle.turnEnd else { return }
            steerSettle.turnEnd = nil
            var finalized: [String] = []
            updateTranscript { finalized = $0.finalizeSteers(interrupted: end == .interrupted) }
            // A message that failed keeps its Retry; the others are settled.
            for id in finalized {
                if case .failed? = userMessage(id: id)?.delivery { continue }
                outgoing[id] = nil
            }
            transcriptDidChange()
        }
    }

    private func settleSteersFromStore() async {
        guard let stored = storedSessionID else { return }
        // A read that fails is silent: the next signal reads again, and the end of the turn settles what is left.
        guard let rows = try? await dashboard.recentMessages(sessionID: stored, profile: target.profile, limit: Self.storedTailLimit),
              !Task.isCancelled else { return }
        let projection = await HistoryProjector.project(rows)
        guard !Task.isCancelled else { return }
        var settled: [ChatTranscript.SteerSettlement] = []
        updateTranscript { settled = $0.settleSteers(from: projection) }
        guard !settled.isEmpty else { return }
        var kept: Set<String> = []
        for steer in settled {
            outgoing[steer.localID] = nil
            // The history shows the steer as `row-N`; the row keeps the view it has now (once: a row carries several steers).
            if kept.insert(steer.storedID).inserted { keepRowIdentity(steer.storedID, of: steer.localID) }
            if let row = Self.rowID(fromItemID: steer.storedID) { controls.books.userRowIDs[steer.localID] = row }
        }
        transcriptDidChange()
    }
}
