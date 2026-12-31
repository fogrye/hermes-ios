import Foundation
import HermesChat
import HermesCore

/// What a send does while a turn runs.
nonisolated enum BusyDelivery: Equatable {
    /// Inject it into the turn after its next tool call (`session.steer`).
    case steer
    /// Keep it on this device and send it when the turn ends.
    case queue
}

/// Busy-turn sends, the local queue, rewinding (regenerate / edit / undo), compression, branching and the context meter.
extension ChatViewModel {
    // MARK: Sending while a turn runs

    /// What a send mid-turn does. The Send button follows the preference; "Add to Queue" (`forceQueue`) always queues.
    /// Attachments cannot ride a steer and a turn parked on an approval would leave it undelivered: both queue.
    nonisolated static func busyDelivery(
        behavior: BusySendBehavior, forceQueue: Bool, hasAttachments: Bool, isBlocked: Bool
    ) -> BusyDelivery {
        forceQueue || behavior == .addToQueue || hasAttachments || isBlocked ? .queue : .steer
    }

    /// Sends the composer's content while a turn runs, as the preference says, or always queued ("Add to Queue" in Send's long-press menu).
    func sendWhileBusy(forceQueue: Bool = false) {
        guard let content = composer.takeContent() else { return }
        composer.haptics.send()
        let delivery = Self.busyDelivery(
            behavior: preferences.busySend, forceQueue: forceQueue, hasAttachments: !content.attachments.isEmpty,
            isBlocked: !transcript.pendingRequests.isEmpty
        )
        switch delivery {
        case .queue:
            controls.isQueuePaused = false
            controls.enqueue(QueuedMessage(text: content.text, attachments: content.attachments))
            // The turn may have ended since the button was drawn: the queue sends at once then.
            drainQueueIfIdle()
        case .steer:
            show(OutgoingMessage(localID: Self.newLocalID(), text: content.text, attachments: [], route: .steer))
        }
    }

    /// "Add to Queue" in Send's long-press menu: queues the draft (a typed slash command is not a message and is left alone).
    func queueDraft() {
        guard transcript.isRunning, controls.editing == nil, composer.canQueue else { return }
        sendWhileBusy(forceQueue: true)
    }

    nonisolated static func newLocalID() -> String { "local-\(UUID().uuidString)" }

    // MARK: Queue

    /// Sends the next queued message once the turn is over (Desktop's queue drain). Never while a delivery is in flight,
    /// an approval waits, the queue is paused, or an edit is in the composer, and never while an earlier message is still
    /// unsettled: one the server holds for its next turn would swallow a second one sent now (merged, and run twice).
    func drainQueueIfIdle() {
        guard !transcript.isRunning, !controls.isQueuePaused, !controls.queue.isEmpty,
              controls.books.pendingDeliveries == 0, transcript.pendingRequests.isEmpty,
              !isReconnecting, !transcript.hasUnsettledOutgoingMessage, let next = controls.popQueued() else { return }
        show(OutgoingMessage(localID: Self.newLocalID(), text: next.text, attachments: next.attachments), kind: .queued)
    }

    func deleteQueued(_ id: QueuedMessage.ID) {
        controls.removeQueued(id: id)
    }

    /// Takes a queued message back into the composer.
    func editQueued(_ id: QueuedMessage.ID) {
        guard let message = controls.removeQueued(id: id) else { return }
        composer.restore(text: message.text, attachments: message.attachments)
    }

    /// Sends a queued message now (the queue strip's "Send now"): into the running turn (`session.steer`), as an ordinary
    /// message when the turn has just ended. Attachments cannot ride a steer, so a queued message with some waits for the
    /// turn to end.
    func sendQueuedNow(_ id: QueuedMessage.ID) {
        guard let message = controls.queue.first(where: { $0.id == id }) else { return }
        let running = transcript.isRunning
        guard !running || message.attachments.isEmpty else { return }
        controls.removeQueued(id: id)
        show(OutgoingMessage(
            localID: Self.newLocalID(), text: message.text, attachments: message.attachments, route: running ? .steer : .submit
        ))
    }

    func resumeQueue() {
        controls.isQueuePaused = false
        drainQueueIfIdle()
    }

    /// The screen is closing: queued messages go back into the draft (they are never sent behind the user's back).
    func restoreQueueToDraft() {
        let held = controls.clearQueue()
        guard !held.isEmpty else { return }
        let texts = held.map(\.text).filter { !$0.isEmpty }
        let typed = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        composer.draft = (texts + (typed.isEmpty ? [] : [typed])).joined(separator: "\n\n")
    }

    /// The chat has a session on the server (a message was sent, or the chat was opened from the list).
    var hasSession: Bool { storedSessionID != nil }

    /// The toolbar holds the context gauge: from the first frame of a chat with a session (a bare ring until the server
    /// reports its window), and for a chat that has a reading already.
    var showsContextGauge: Bool { hasSession || controls.meter != nil }

    // MARK: Context

    /// What a freshly attached session tells: the context window and the standing goal.
    func loadControls(runtimeID: String) async {
        async let goal: Void = refreshGoal(runtimeID: runtimeID)
        await refreshMeter(runtimeID: runtimeID)
        await goal
    }

    func refreshMeter(runtimeID: String? = nil) async {
        guard let runtimeID = runtimeID ?? runtime?.runtimeID else { return }
        controls.isLoadingBreakdown = true
        defer { controls.isLoadingBreakdown = false }
        if let breakdown = try? await gateway.contextBreakdown(runtimeID: runtimeID) { controls.apply(breakdown: breakdown) }
    }

    // MARK: Rewinding

    /// The server row id of a user message: history rows carry it in their id, sent ones got it with the submit receipt.
    func persistedRowID(of itemID: String) -> Int? {
        if let id = Self.rowID(fromItemID: itemID) { return id }
        return controls.books.userRowIDs[itemID]
    }

    nonisolated static func rowID(fromItemID id: String) -> Int? {
        guard id.hasPrefix("row-") else { return nil }
        return Int(id.dropFirst(4))
    }

    /// The user message that opened the reply `itemID` belongs to (the nearest user message before it).
    func userMessage(before itemID: String) -> UserMessage? {
        guard let index = transcript.items.firstIndex(where: { $0.id == itemID }) else { return nil }
        for item in transcript.items[..<index].reversed() {
            if case let .user(message) = item, !message.isUnsent { return message }
        }
        return nil
    }

    /// The newest user message the server has.
    var lastSentUserMessage: UserMessage? {
        for item in transcript.items.reversed() {
            if case let .user(message) = item, !message.isUnsent { return message }
        }
        return nil
    }

    /// The user turns after `itemID`: what a rewind to it archives.
    func laterUserTurns(after itemID: String) -> Int {
        guard let index = transcript.items.firstIndex(where: { $0.id == itemID }) else { return 0 }
        return transcript.items[(index + 1)...].reduce(0) { count, item in
            if case .user = item { count + 1 } else { count }
        }
    }

    /// A rewind needs an idle chat with a loaded transcript.
    var canRewind: Bool { !isRunning && phase == .ready && !controls.isRewinding && controls.editing == nil }

    /// What the "…" menu reads instead of the transcript (`isRunning`, `lastSentUserMessage`): both come from mirrors
    /// `transcriptDidChange` keeps, so a streamed batch does not re-evaluate the menu.
    var isRunningMirror: Bool { composer.isTurnRunning }
    var canUndoFromMenu: Bool {
        !composer.isTurnRunning && phase == .ready && !controls.isRewinding && controls.editing == nil && hasSentUserMessage
    }

    /// Menu "Regenerate" on a reply (or Retry on an error): runs the user turn before `itemID` again.
    func requestRegenerate(fromItem itemID: String) {
        guard canRewind, let message = userMessage(before: itemID) else { return }
        Task { await prepareRewind(.regenerate, of: message, text: message.text) }
    }

    /// Retry on the newest error: the last user turn again.
    func retryLastTurn() {
        guard let message = lastSentUserMessage else { return }
        guard canRewind, !message.text.isEmpty || !message.attachments.isEmpty else { return }
        Task { await prepareRewind(.regenerate, of: message, text: message.text) }
    }

    /// Menu "Edit & Resend" on a user message: the text goes into the composer; sending it rewinds the chat to this message.
    func beginEdit(itemID: String) {
        guard canRewind, let item = transcript.items.first(where: { $0.id == itemID }), case let .user(message) = item,
              !message.isUnsent else { return }
        Task {
            guard let rowID = await resolveRowID(of: message) else {
                errorMessage = "This message is no longer in the server's history (it may have been compressed away)."
                return
            }
            controls.editing = EditTarget(
                itemID: itemID, rowID: rowID, originalText: message.text, keptAttachments: message.attachments
            )
            composer.draft = message.text
            composer.requestFocus()
        }
    }

    func cancelEdit() {
        guard controls.editing != nil else { return }
        controls.editing = nil
        composer.draft = ""
    }

    /// Sends the composer's text as the edit of `controls.editing`.
    func commitEdit() {
        guard let edit = controls.editing, let content = composer.takeContent() else { return }
        controls.editing = nil
        composer.haptics.send()
        let request = RewindRequest(
            kind: .edit, itemID: edit.itemID, rowID: edit.rowID, text: content.text, keptAttachments: edit.keptAttachments
        )
        askOrRewind(request)
    }

    private func prepareRewind(_ kind: RewindRequest.Kind, of message: UserMessage, text: String) async {
        guard let rowID = await resolveRowID(of: message) else {
            errorMessage = "This message is no longer in the server's history (it may have been compressed away)."
            return
        }
        var sendText = text
        // A skill invocation is stored as its whole body; typing it again means invoking the skill again.
        if SlashCommandLine(text) != nil, message.attachments.isEmpty {
            do {
                let live = try await ensureSession()
                let line = SlashCommandLine(text)!
                let outcome = try await gateway.runSlash(runtimeID: live.runtimeID, name: line.name, argument: line.argument)
                if case let .skill(body, _, _) = outcome {
                    sendText = body
                }
            } catch {
                errorMessage = ErrorText.describe(error)
                return
            }
        }
        askOrRewind(RewindRequest(
            kind: kind, itemID: message.id, rowID: rowID, text: sendText, keptAttachments: message.attachments
        ))
    }

    /// A rewind that archives later user turns asks first.
    private func askOrRewind(_ request: RewindRequest) {
        let later = laterUserTurns(after: request.itemID)
        if later > 0 {
            controls.confirmation = .rewind(request, laterTurns: later)
        } else {
            performRewind(request, confirmedDeep: false)
        }
    }

    /// The confirmation was dismissed without a choice: nothing happens, and an edit that was waiting for it is back in
    /// the composer (it was taken out when it was sent), still an edit of the same message.
    func cancelConfirmation() {
        guard let confirmation = controls.confirmation else { return }
        controls.confirmation = nil
        guard case let .rewind(request, _) = confirmation, request.kind == .edit else { return }
        controls.editing = EditTarget(
            itemID: request.itemID, rowID: request.rowID, originalText: request.text, keptAttachments: request.keptAttachments
        )
        composer.draft = request.text
        composer.requestFocus()
    }

    func confirm(_ confirmation: ControlConfirmation) {
        controls.confirmation = nil
        switch confirmation {
        case let .rewind(request, laterTurns): performRewind(request, confirmedDeep: laterTurns > 0)
        case .undo: Task { await performUndo() }
        case let .compress(focus): Task { await compress(focus: focus) }
        }
    }

    /// Drops the user turn and everything after it, then sends the text as a new turn (`prompt.submit` with a truncation).
    func performRewind(_ request: RewindRequest, confirmedDeep: Bool) {
        guard !transcript.isRunning else { return }
        let localID = Self.newLocalID()
        controls.books.rewindBackups[localID] = transcript
        controls.isRewinding = true
        var plan = RewindPlan(kind: request.kind, truncation: Truncation(rowID: request.rowID, confirmedDeep: confirmedDeep))
        for attachment in request.keptAttachments {
            switch attachment.kind {
            case .image: plan.pictures.append(attachment)
            case .file: plan.fileRefs.append("@file:\(attachment.path)")
            }
        }
        updateTranscript { $0.truncate(fromItem: request.itemID) }
        show(
            OutgoingMessage(localID: localID, text: request.text, attachments: [], route: .rewind(plan)),
            preview: request.keptAttachments
        )
    }

    /// The server refused (or never got) a rewind: the transcript comes back as it was.
    func rewindFailed(_ message: OutgoingMessage, plan: RewindPlan, error: any Error, failure: UploadFailure?) {
        controls.isRewinding = false
        if let backup = controls.books.rewindBackups.removeValue(forKey: message.localID) {
            updateTranscript { $0 = backup }
        } else {
            updateTranscript { $0.removeItem(id: message.localID) }
        }
        outgoing[message.localID] = nil
        let what = plan.kind == .regenerate ? "Regenerate" : "Edit"
        if let cut = error as? RewindSendFailure {
            // The server already cut the chat: its copy is the truth, not the backup.
            errorMessage = "\(what) failed: \(failure?.message ?? ErrorText.describe(cut.underlying))"
            Task { await reloadHistory() }
        } else if case GatewayError.rpc(let code, _) = error, code == 4018 {
            errorMessage = "\(what) failed: this message is no longer in the server's history (it may have been compressed away)."
            Task { await reloadHistory() }
        } else {
            errorMessage = "\(what) failed: \(failure?.message ?? ErrorText.describe(error))"
        }
        if plan.kind == .edit { composer.restore(text: message.text, attachments: []) }
        saveDraftKeepingStored()
        transcriptDidChange()
    }

    func rewindSucceeded(localID: String) {
        controls.isRewinding = false
        controls.books.rewindBackups[localID] = nil
    }

    /// The server row id of `message`: its id when it came from the history, the receipt's when it was sent here, else the
    /// matching row of the stored transcript (the same text, the same occurrence).
    private func resolveRowID(of message: UserMessage) async -> Int? {
        if let id = persistedRowID(of: message.id) { return id }
        guard let stored = storedSessionID else { return nil }
        guard let rows = try? await dashboard.messages(sessionID: stored, profile: target.profile) else { return nil }
        let userTexts = transcript.items.compactMap { item -> String? in
            if case let .user(user) = item, user.text == message.text { return user.id }
            return nil
        }
        let occurrence = userTexts.firstIndex(of: message.id) ?? 0
        let matches = rows.filter { $0.role == .user && UserContentParser.parse($0.content).text == message.text }
        guard occurrence < matches.count else { return matches.last?.rowID }
        return matches[occurrence].rowID
    }

    /// Replaces the transcript with the server's copy (after a compression or a refused rewind).
    func reloadHistory() async {
        guard let stored = storedSessionID else { return }
        guard let rows = try? await dashboard.messages(sessionID: stored, profile: target.profile) else { return }
        let key = SessionKey(id: stored, profile: target.profile)
        let projection = await HistoryProjector.project(rows, reusing: context.transcripts.history(for: key))
        context.transcripts.store(rows, projection: projection, for: key)
        updateTranscript { $0.replaceHistory(projection) }
        transcriptDidChange()
    }

    // MARK: Undo

    /// Header menu "Undo Last Turn": asks first (it removes the last message and its reply).
    func requestUndo() {
        guard canRewind, let last = lastSentUserMessage else { return }
        controls.confirmation = .undo(removing: laterUserTurns(after: last.id) + 1)
    }

    /// Drops the last `turns` user turns (one by one: the server undoes one per call); the oldest dropped message goes back
    /// into the composer (Desktop's `/undo`).
    func performUndo(turns: Int = 1) async {
        guard canRewind else { return }
        let sent = transcript.items.compactMap { item -> UserMessage? in
            if case let .user(message) = item, !message.isUnsent { message } else { nil }
        }
        guard !sent.isEmpty else { return }
        controls.isRewinding = true
        defer { controls.isRewinding = false }
        var removedTurns = 0
        do {
            let live = try await ensureSession()
            for _ in 0..<min(turns, sent.count) {
                guard try await gateway.undo(runtimeID: live.runtimeID) > 0 else { break }
                removedTurns += 1
            }
        } catch {
            errorMessage = Self.undoFailure(error)
        }
        guard removedTurns > 0 else {
            if errorMessage == nil { controls.notice = "Nothing to undo." }
            return
        }
        let oldest = sent[sent.count - removedTurns]
        updateTranscript { $0.truncate(fromItem: oldest.id) }
        transcriptDidChange()
        composer.restore(text: oldest.text, attachments: [])
        saveDraftKeepingStored()
        composer.requestFocus()
        await refreshMeter()
    }

    nonisolated static func undoFailure(_ error: any Error) -> String {
        if case GatewayError.rpc(let code, let message) = error, code == 4009 { return message }
        return "Undo failed: \(ErrorText.describe(error))"
    }

    // MARK: Compression

    func requestCompress(focus: String? = nil) {
        guard !isRunning, !controls.isCompressing else { return }
        controls.confirmation = .compress(focus: focus)
    }

    /// Folds older messages into a summary (`session.compress`); the transcript is reloaded when it changed.
    func compress(focus: String?) async {
        guard !controls.isCompressing else { return }
        controls.isCompressing = true
        defer { controls.isCompressing = false }
        do {
            let live = try await ensureSession()
            let result = try await gateway.compress(runtimeID: live.runtimeID, focus: focus)
            if result.changedTranscript { await reloadHistory() }
            controls.notice = result.summary.isEmpty ? "Context compression finished." : result.summary
            await refreshMeter()
        } catch {
            if case GatewayError.rpc(let code, let message) = error, code == 4009 {
                errorMessage = message
            } else {
                errorMessage = "Could not compress the conversation: \(ErrorText.describe(error))"
            }
        }
    }

    // MARK: Branching

    /// "Branch" under the newest reply (and `/branch`): a new chat that shares this one's history so far; it opens on top of this one.
    /// The child's transcript is fetched before the push and stored in the cache, so the pushed screen shows its history in
    /// its first frame (not a skeleton that the history replaces a moment later); a failed read just opens it the slow way.
    func branchChat(messageCount: Int? = nil) async {
        do {
            let live = try await ensureSession()
            let branched = try await gateway.branch(runtimeID: live.runtimeID, messageCount: messageCount)
            if let rows = try? await dashboard.messages(sessionID: branched.storedID, profile: target.profile) {
                let projection = await HistoryProjector.project(rows)
                context.transcripts.store(rows, projection: projection, for: SessionKey(id: branched.storedID, profile: target.profile))
            }
            let summary = SessionSummary(
                id: branched.storedID, title: branched.title.isEmpty ? nil : branched.title, messageCount: branched.messageCount,
                profile: target.profile, forkParentID: branched.parentID ?? storedSessionID
            )
            context.sessionCreated()
            context.ownSession(branched.storedID)
            controls.navigation = .push(.session(summary))
        } catch {
            errorMessage = "Branch failed: \(ErrorText.describe(error))"
        }
    }
}

/// What a rewinding send does besides sending its text.
nonisolated struct RewindPlan: Equatable {
    var kind: RewindRequest.Kind
    var truncation: Truncation
    /// Pictures the rewound message carried: uploaded again for the new turn.
    var pictures: [MessageAttachment] = []
    /// Files it carried: referenced again in the text.
    var fileRefs: [String] = []
}

extension UserMessage {
    /// Not (yet) in the server's history: still sending, or it failed.
    var isUnsent: Bool {
        switch delivery {
        case .sending, .waiting, .failed: true
        case .sent, .queued, .steering, .steered: false
        }
    }
}

extension ChatTranscript {
    /// A message of ours is still on its way (`show` refreshes the transcript before its delivery is counted, so a drain
    /// triggered by that refresh would otherwise send the next message first), the server took it while it was still
    /// finishing a turn and holds it for the next one, or a steer waits for the turn to take it (a turn that ends first runs
    /// it as its next turn).
    var hasUnsettledOutgoingMessage: Bool {
        items.contains {
            guard case let .user(message) = $0 else { return false }
            return message.delivery == .sending || message.delivery == .waiting || message.delivery == .queued
                || message.delivery == .steering
        }
    }
}
