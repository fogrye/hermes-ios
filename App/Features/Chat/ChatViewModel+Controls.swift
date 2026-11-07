import Foundation
import HermesChat
import HermesCore

/// What a send does while a turn runs (the follow-up modes: Steer, Redirect, Send Next, Ask Aside, Run in Background).
nonisolated enum BusyRoute: Equatable, CaseIterable {
    /// Inject it into the turn after its next tool call.
    case steer
    /// Stop the reply and continue the turn with it.
    case redirect
    /// Keep it on this device and send it when the turn ends.
    case queue
    /// Ask it as a side question (`/btw`): answered beside the turn, which keeps running.
    case aside
    /// Run it as its own task (`/bg`) on a fresh agent; the result lands in the chat when it is done.
    case background

    /// The route the server's `display.busy_input_mode` names.
    init(_ mode: BusyInputMode) {
        switch mode {
        case .queue: self = .queue
        case .steer: self = .steer
        case .interrupt: self = .redirect
        }
    }
}

/// Busy-turn sends, the local queue, rewinding (regenerate / edit / undo), compression, branching and the context meter.
extension ChatViewModel {
    // MARK: Sending while a turn runs

    /// The route a send mid-turn takes. Attachments cannot ride a correction or a side task: they wait for the next turn.
    /// Without a pick, a turn parked on an approval queues too (a steer would sit undelivered behind it); otherwise the
    /// server's policy rules (Desktop's `deriveBusySubmitState`). A pick (the chip) or an explicit route (the send
    /// button's menu) is the user's word.
    nonisolated static func busyRoute(
        picked: BusyRoute?, mode: BusyInputMode, hasAttachments: Bool, isBlocked: Bool
    ) -> BusyRoute {
        if hasAttachments { return .queue }
        if let picked { return picked }
        return isBlocked ? .queue : BusyRoute(mode)
    }

    /// Sends the composer's content while a turn runs. `route == nil` follows the chip, else the policy; an explicit route
    /// comes from the send button's menu.
    func sendWhileBusy(_ route: BusyRoute? = nil) {
        guard let content = composer.takeContent() else { return }
        composer.haptics.send()
        let chosen = Self.busyRoute(
            picked: route ?? controls.followUp, mode: controls.busyMode, hasAttachments: !content.attachments.isEmpty,
            isBlocked: !transcript.pendingRequests.isEmpty
        )
        switch chosen {
        case .queue:
            controls.isQueuePaused = false
            controls.enqueue(QueuedMessage(text: content.text, attachments: content.attachments))
        case .steer:
            show(OutgoingMessage(localID: Self.newLocalID(), text: content.text, attachments: [], route: .steer))
        case .redirect:
            show(OutgoingMessage(localID: Self.newLocalID(), text: content.text, attachments: [], route: .redirect))
        case .aside:
            startSideTask(.aside, text: content.text)
        case .background:
            startSideTask(.background, text: content.text)
        }
    }

    nonisolated static func newLocalID() -> String { "local-\(UUID().uuidString)" }

    // MARK: Queue

    /// Sends the next queued message once the turn is over (Desktop's queue drain). Never while a delivery is in flight,
    /// an approval waits, the queue is paused, or an edit is in the composer.
    func drainQueueIfIdle() {
        guard !transcript.isRunning, !controls.isQueuePaused, !controls.queue.isEmpty,
              controls.books.pendingDeliveries == 0, transcript.pendingRequests.isEmpty,
              !isReconnecting, let next = controls.popQueued() else { return }
        show(OutgoingMessage(localID: Self.newLocalID(), text: next.text, attachments: next.attachments))
    }

    func deleteQueued(_ id: QueuedMessage.ID) {
        controls.removeQueued(id: id)
    }

    /// Takes a queued message back into the composer.
    func editQueued(_ id: QueuedMessage.ID) {
        guard let message = controls.removeQueued(id: id) else { return }
        composer.restore(text: message.text, attachments: message.attachments)
    }

    /// Sends a queued message into the running turn now (Desktop's "Steer — redirect the live turn now").
    func steerQueued(_ id: QueuedMessage.ID) {
        guard let message = controls.queue.first(where: { $0.id == id }), message.attachments.isEmpty else { return }
        controls.removeQueued(id: id)
        if transcript.isRunning {
            show(OutgoingMessage(localID: Self.newLocalID(), text: message.text, attachments: [], route: .redirect))
        } else {
            show(OutgoingMessage(localID: Self.newLocalID(), text: message.text, attachments: []))
        }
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

    // MARK: Context

    /// What a freshly attached session tells: how a busy send behaves, the context window and the standing goal.
    func loadControls(runtimeID: String) async {
        if let mode = try? await gateway.busyMode(runtimeID: runtimeID) { controls.setBusyMode(mode) }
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
            case .image: plan.hostImagePaths.append(attachment.path)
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
    func rewindFailed(_ message: OutgoingMessage, plan: RewindPlan, error: any Error) {
        controls.isRewinding = false
        if let backup = controls.books.rewindBackups.removeValue(forKey: message.localID) {
            updateTranscript { $0 = backup }
        } else {
            updateTranscript { $0.removeItem(id: message.localID) }
        }
        outgoing[message.localID] = nil
        let what = plan.kind == .regenerate ? "Regenerate" : "Edit"
        if case GatewayError.rpc(let code, _) = error, code == 4018 {
            errorMessage = "\(what) failed: this message is no longer in the server's history (it may have been compressed away)."
            Task { await reloadHistory() }
        } else {
            errorMessage = "\(what) failed: \(ErrorText.describe(error))"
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

    /// Menu "Branch Chat": a new chat that shares this one's history so far; it opens on top of this one.
    func branchChat(messageCount: Int? = nil) async {
        do {
            let live = try await ensureSession()
            let branched = try await gateway.branch(runtimeID: live.runtimeID, messageCount: messageCount)
            let summary = SessionSummary(
                id: branched.storedID, title: branched.title.isEmpty ? nil : branched.title, messageCount: branched.messageCount,
                profile: target.profile, forkParentID: branched.parentID ?? storedSessionID
            )
            context.sessionCreated()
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
    /// Pictures the rewound message carried: queued again from where they already are on the host.
    var hostImagePaths: [String] = []
    /// Files it carried: referenced again in the text.
    var fileRefs: [String] = []
}

extension UserMessage {
    /// Not (yet) in the server's history: still sending, or it failed.
    var isUnsent: Bool {
        switch delivery {
        case .sending, .failed: true
        case .sent, .queued, .steered, .redirected: false
        }
    }
}
