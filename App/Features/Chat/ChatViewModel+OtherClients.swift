import Foundation
import HermesChat
import HermesCore

/// What a chat keeps while it looks for what other clients added (`ChatViewModel+OtherClients`).
struct OtherClientSync {
    /// The one read of the stored rows that runs; a request that comes in meanwhile is answered by a second read after it.
    var task: Task<Void, Never>?
    var again = false
    /// The stored history has to replace the transcript, but a turn runs: it waits for the turn's end.
    var reloadAfterTurn = false
    /// A quiet read that is waiting for its moment (a burst of `sessions.changed` makes one).
    var probe: Task<Void, Never>?
    var lastProbe: Date?
}

/// Other clients writing to a chat that is open here.
///
/// The gateway fans every event of a session out to all the clients attached to it, so the reply of a turn another client
/// sent streams in here as it does for a turn of this device. What no event carries is the message that started it:
/// `message.start` holds a turn id and nothing else, and the user row is only stored. Hermes Desktop therefore reads the
/// stored rows again when `sessions.changed` says the store moved, when its window is looked at again and after a reconnect
/// (`use-background-sync.ts`). This does the same without waiting for the turn to end:
///
/// - **`message.start` of a turn this device did not send**: the tail of the stored rows is read (the gateway writes the
///   user row at submit, before the turn runs) and the message that is missing, with its pictures and files, is put in front of
///   the turn's output (`ChatTranscript.adoptStoredUserMessages`).
/// - **`sessions.changed`** while nothing runs, and **returning to the app**: a quiet read of the same tail, throttled; a
///   message another client sent while no turn runs here (or any case the splice cannot place) reloads the whole history,
///   as opening the chat does.
/// - **An edit or rewind elsewhere** (the stored rows no longer hold a message this transcript shows) while its turn runs: when
///   the read reached the start of the chat, its rows replace what stands before the turn right away
///   (`ChatTranscript.replaceHistoryBeneathRunningTurn`), under the turn's own output, so the old turns never stay above the new
///   reply for as long as the turn takes (or the server leaves it hanging). A read that does not reach the start of the chat
///   cannot say what the old part holds, so that replacement waits for the turn's end.
extension ChatViewModel {
    /// How many of the newest stored rows a look at the tail reads: enough for several turns with tool calls.
    nonisolated static let storedTailLimit = 60
    /// A quiet read follows a burst of `sessions.changed` after this long, and no sooner than `quietReadGap` after the last.
    nonisolated static let quietReadDelay: Duration = .seconds(1)
    nonisolated static let quietReadGap: TimeInterval = 4

    // MARK: Signals

    /// A turn started in this chat (`message.start`): when this device is not the one sending, another client is.
    func noteTurnStarted() {
        guard controls.books.pendingDeliveries == 0, !awaitsStartedTurn else { return }
        readStoredTail()
    }

    /// `sessions.changed`: the store moved. Nothing to learn while a turn runs here (its events say it) or a send is under way.
    func sessionsChanged() {
        guard canReadQuietly, otherClients.probe == nil else { return }
        let current = now()
        let sinceLast = otherClients.lastProbe.map { current.timeIntervalSince($0) } ?? .infinity
        let wait = max(Self.quietReadDelay, .seconds(max(0, Self.quietReadGap - sinceLast)))
        otherClients.probe = Task { [weak self, sleep] in
            try? await sleep(wait)
            guard !Task.isCancelled, let self else { return }
            otherClients.probe = nil
            guard canReadQuietly else { return }
            otherClients.lastProbe = self.now()
            readStoredTail()
        }
    }

    /// The app is in front again: another client may have written while it was away.
    func appBecameActive() {
        guard canReadQuietly else { return }
        otherClients.lastProbe = now()
        readStoredTail()
    }

    /// The turn that ran here ended: a reload that had to wait for it happens now.
    func turnEndedForOtherClients() {
        guard otherClients.reloadAfterTurn else { return }
        otherClients.reloadAfterTurn = false
        Task { [weak self] in await self?.reloadForOtherClients() }
    }

    private var canReadQuietly: Bool {
        guard hasLoadedHistory, storedSessionID != nil, case .ready = phase else { return false }
        return !transcript.isRunning && controls.books.pendingDeliveries == 0 && !isReconnecting
    }

    // MARK: Reading

    /// Reads the newest stored rows and puts in what this transcript is missing. One read at a time; a request that arrives
    /// during one is answered by a second read after it.
    private func readStoredTail() {
        guard hasLoadedHistory, storedSessionID != nil else { return }
        if otherClients.task != nil {
            otherClients.again = true
            return
        }
        otherClients.task = Task { [weak self] in
            await self?.adoptStoredTail()
            guard let self else { return }
            otherClients.task = nil
            if otherClients.again {
                otherClients.again = false
                readStoredTail()
            }
        }
    }

    private func adoptStoredTail() async {
        guard let stored = storedSessionID else { return }
        let sends = sendCount
        // A read that fails is silent: it is a look to see whether anything changed, and the next signal looks again.
        guard let rows = try? await dashboard.recentMessages(sessionID: stored, profile: target.profile, limit: Self.storedTailLimit),
              !Task.isCancelled else { return }
        let projection = await HistoryProjector.project(rows)
        // A message this device sent while the rows came in (a rewind drops turns the stored rows still hold, until the server
        // has the rewind) makes them older than what the chat shows: a turn runs, and the turn the rewind dropped would be
        // taken for one another client sent and put back. The next signal looks again.
        guard !Task.isCancelled, sendCount == sends, controls.books.pendingDeliveries == 0 else { return }
        let known = Set(controls.books.userRowIDs.values)
        var result = ChatTranscript.StoredUserSync.upToDate
        let complete = rows.count < Self.storedTailLimit
        updateTranscript {
            result = $0.adoptStoredUserMessages(from: projection, knownRowIDs: known, tailIsComplete: complete, at: now())
        }
        switch result {
        case .upToDate:
            break
        case .adopted:
            // The cached copy of this chat lacks what was just added.
            context.transcripts.remove(SessionKey(id: stored, profile: target.profile))
            transcriptDidChange()
        case .needsReload:
            if transcript.isRunning {
                var placed = false
                if complete { updateTranscript { placed = $0.replaceHistoryBeneathRunningTurn(from: projection, at: now()) } }
                if placed {
                    context.transcripts.remove(SessionKey(id: stored, profile: target.profile))
                    transcriptDidChange()
                } else {
                    otherClients.reloadAfterTurn = true
                }
            } else {
                await reloadForOtherClients()
            }
        }
    }

    /// The whole stored transcript replaces what the chat shows, as opening it does (without the resume): the stored rows
    /// are the truth about where what another client wrote belongs. Local messages that are still unsent stay.
    func reloadForOtherClients() async {
        guard let stored = storedSessionID else { return }
        beginHolding()
        defer {
            endHolding()
            attachBuffer.sent = []
        }
        do {
            let rows = try await dashboard.messages(sessionID: stored, profile: target.profile)
            let key = SessionKey(id: stored, profile: target.profile)
            let projection = await HistoryProjector.project(rows, reusing: context.transcripts.history(for: key))
            try Task.checkCancellation()
            // A turn started while the rows came in (its events are held): it places its own message and output.
            guard !transcript.isRunning else {
                otherClients.reloadAfterTurn = true
                return
            }
            context.transcripts.store(rows, projection: projection, for: key)
            eventsAtLoad = eventCount
            updateTranscript { $0.replaceHistory(projection) }
            let sentMeanwhile = reinstateMessagesSentDuringAttach()
            if sentMeanwhile { updateTranscript { $0.setRunning(true, at: now()) } }
            transcriptDidChange()
        } catch {
            // Silent, like the look that asked for it: the next signal tries again.
        }
    }
}
