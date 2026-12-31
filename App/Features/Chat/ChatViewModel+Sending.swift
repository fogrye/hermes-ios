import Foundation
import HermesChat
import HermesCore
import HermesMedia

/// Sending: the message shows at once, delivery (session open, uploads, submit) continues in the background.
extension ChatViewModel {
    /// Sends the composer's draft and attachments: an edit in progress rewinds the chat, a typed slash command runs, a
    /// send while a turn runs follows the busy policy, anything else is a new message.
    func send() {
        if controls.editing != nil {
            commitEdit()
            return
        }
        if composer.attachments.isEmpty, composer.isSendEnabled, let line = SlashCommandLine(composer.draft) {
            _ = composer.takeContent()
            composer.suggestions?.dismiss(draft: "")
            composer.haptics.send()
            Task { await runCommand(line) }
            return
        }
        // A single open question waits and the composer says "Or answer in your own words": the draft is the answer.
        if composer.attachments.isEmpty, composer.isSendEnabled, let (request, question) = singleClarifyQuestion,
           let content = composer.takeContent() {
            composer.haptics.send()
            answer(request, answers: [question.id: content.text])
            return
        }
        if transcript.isRunning {
            sendWhileBusy()
            return
        }
        guard let content = composer.takeContent() else { return }
        composer.haptics.send()
        // Typing a message after Stop continues the queue behind it.
        controls.isQueuePaused = false
        show(OutgoingMessage(localID: Self.newLocalID(), text: content.text, attachments: content.attachments))
    }

    /// The pending clarify request with exactly one question, if any.
    var singleClarifyQuestion: (ClarifyRequest, ClarifyQuestion)? {
        for case let .clarify(request) in transcript.pendingRequests where request.questions.count == 1 {
            return (request, request.questions[0])
        }
        return nil
    }

    /// The message shows at once as the newest user row (the view jumps to the end and follows it); delivery follows in
    /// order. `preview` replaces the attachment thumbnails (a rewound message keeps the ones it already has on the host).
    /// `kind` says how the transcript scrolls for it (a queued message that goes out by itself does not pull a reader away).
    func show(_ message: OutgoingMessage, preview: [MessageAttachment]? = nil, kind: ChatFollowRule.SendKind = .message) {
        outgoing[message.localID] = message
        animateNewRows()
        let thumbnails = preview ?? message.attachments.map(Self.preview(of:))
        let shown = message.displayText ?? message.text
        // The socket is down: the message is shown as waiting for it (not as a turn that runs) and goes out when it is back.
        let waits = holdsBack(message)
        updateTranscript {
            $0.appendLocalUserMessage(
                id: message.localID, text: shown, attachments: thumbnails, at: now(), delivery: waits ? .waiting : .sending
            )
        }
        sendKind = kind
        sendCount += 1
        if waits { park(message) }
        transcriptDidChange()
        if !waits { enqueueDelivery(message) }
    }

    /// Resends a message whose delivery failed.
    func retry(messageID: String) {
        guard let message = outgoing[messageID], transcript.items.contains(where: {
            if case let .user(user) = $0, user.id == messageID, case .failed = user.delivery { return true }
            return false
        }) else { return }
        // Still no connection: it waits for it like any message sent now (and is asked about the stored tail before it goes).
        let waits = holdsBack(message)
        updateTranscript { $0.updateDelivery(of: messageID, to: waits ? .waiting : .sending) }
        if waits { park(message) }
        // It is on its way again: the saved draft no longer holds its text.
        saveDraft()
        transcriptDidChange()
        if !waits { enqueueDelivery(message) }
    }

    /// Messages that were not delivered, oldest first: their rows (with Retry) are the one place they are in while the chat
    /// is open. The saved draft holds their text too, so that leaving the chat loses nothing.
    private var undelivered: [OutgoingMessage] {
        transcript.items.compactMap { item in
            guard case let .user(user) = item, case .failed = user.delivery else { return nil }
            return outgoing[user.id]
        }
    }

    var draftToKeep: String {
        let texts = undelivered.map(\.text).filter { !$0.isEmpty }
        guard !texts.isEmpty else { return composer.draft }
        let typed = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return (texts + (typed.isEmpty ? [] : [typed])).joined(separator: "\n\n")
    }

    /// The screen closes: what was not delivered moves into the composer (which keeps its pictures and files) and its row
    /// goes.
    func restoreUndeliveredToDraft() {
        for message in undelivered.reversed() {
            composer.restore(text: message.text, attachments: message.attachments)
            outgoing[message.localID] = nil
            updateTranscript { $0.removeItem(id: message.localID) }
        }
        transcriptDidChange()
    }

    func enqueueDelivery(_ message: OutgoingMessage) {
        controls.books.pendingDeliveries += 1
        let previous = deliveryChain
        deliveryChain = Task { [weak self] in
            await previous?.value
            await self?.deliver(message)
            self?.deliveryFinished()
        }
    }

    private func deliveryFinished() {
        controls.books.pendingDeliveries = max(0, controls.books.pendingDeliveries - 1)
        drainQueueIfIdle()
    }

    private func deliver(_ message: OutgoingMessage) async {
        var staged = Staged()
        var runtimeID: String?
        var submitted = false
        do {
            // An earlier attempt may have reached the server without an answer: it is never sent twice.
            if await adoptedStoredCopy(of: message) { return }
            // The bytes go first, over HTTP: no socket is needed, and a picture that cannot go out creates no chat.
            try await uploadPictures(of: message, into: &staged)
            let live = try await ensureSession()
            context.ownSession(live.storedID)
            runtimeID = live.runtimeID
            try await attach(message, runtimeID: live.runtimeID, into: &staged)
            var text = ([promptText(for: message)] + staged.refs).filter { !$0.isEmpty }.joined(separator: "\n\n")
            if text.isEmpty, !staged.images.isEmpty { text = Self.imageOnlyPrompt }
            submitted = true
            let eventsBefore = eventCount
            let receipt = try await submit(message, text: text, runtimeID: live.runtimeID)
            context.messageSent(live.storedID)
            // A steer waits for the turn to take it; Retry stays possible if the turn never does (`finalizeSteers`).
            if receipt.status != .steered { outgoing[message.localID] = nil }
            if let rowID = receipt.userRowID { controls.books.userRowIDs[message.localID] = rowID }
            if case .rewind = message.route { rewindSucceeded(localID: message.localID) }
            record(receipt, for: message)
            if let rowID = receipt.userRowID {
                // The history will show this message as `row-N`; the row keeps the view it has now.
                keepRowIdentity("row-\(rowID)", of: message.localID)
            }
            let inTurn = receipt.status == .steered
            if attachBuffer.isHolding, receipt.status != .queued, !inTurn, let sent = userMessage(id: message.localID) {
                attachBuffer.sent.append(.init(message: sent, rowID: receipt.userRowID))
            }
            if receipt.status != .queued, !inTurn, eventCount == eventsBefore, !transcript.isRunning {
                updateTranscript { $0.setRunning(true, at: now()) }
            }
            transcriptDidChange()
            // The turn may have taken it in before this answer came back: its events went by while the row was still sending.
            if receipt.status == .steered { readSteers() }
        } catch {
            // No answer came: it may be on the server all the same, and then its turn is this phone's.
            if submitted, Self.mayHaveReachedServer(error), let stored = storedSessionID { context.messageSent(stored) }
            let failure = Self.uploadFailure(of: message, step: staged.step, error: error)
            if let failure { context.uploadFailed(failure) }
            await deliveryFailed(
                message, error: error, failure: failure, runtimeID: runtimeID, stagedImages: staged.images, submitted: submitted
            )
        }
    }

    /// What a delivery has put on the host so far.
    private struct Staged {
        var images: [String] = []
        var refs: [String] = []
        /// The attachment in hand, for the failure's words.
        var step: (stage: UploadFailure.Stage, number: Int)?
        /// The pictures of a rewound message, read back from the host.
        var rewound: [(name: String, key: String, data: Data)] = []
    }

    /// Sends the message's pictures to the host's upload folder. Those of a rewound message are read back and uploaded
    /// again, before the chat is cut: a submit cannot name the copy the server keeps.
    private func uploadPictures(of message: OutgoingMessage, into staged: inout Staged) async throws {
        defer { uploadNote = nil }
        let pictures = message.attachments.enumerated().filter { $0.element.kind == .image }
        for (index, picture) in pictures {
            staged.step = (.upload, index + 1)
            try await upload(
                picture.data, mimeType: picture.mimeType, name: picture.filename, key: picture.id.uuidString,
                of: message.localID, number: index + 1, count: message.attachments.count
            )
        }
        guard case let .rewind(plan) = message.route else { return }
        for (index, picture) in plan.pictures.enumerated() {
            staged.step = (.read, index + 1)
            let data = if let local = picture.localPreview { local } else { try await dashboard.media(path: picture.path) }
            staged.rewound.append((picture.name, picture.path, data))
            staged.step = (.upload, index + 1)
            try await upload(
                data, mimeType: "image/jpeg", name: picture.name, key: picture.path,
                of: message.localID, number: index + 1, count: plan.pictures.count
            )
        }
    }

    /// One picture over HTTP, tried three times when the network drops it (a repeat only leaves an unused file behind).
    /// A server without the route is left for `attach` to send the bytes over the socket.
    private func upload(
        _ data: Data, mimeType: String, name: String, key: String, of localID: String, number: Int, count: Int
    ) async throws {
        guard !lacksImageRoute, outgoing[localID]?.uploaded[key] == nil else { return }
        let subject = count == 1 ? "picture" : "picture \(number) of \(count)"
        uploadNote = "Uploading \(subject)…"
        var attempt = 0
        while true {
            do {
                let image = try await dashboard.uploadImage(
                    data, mimeType: mimeType, filename: name, profile: target.profile
                ) { [weak self] progress in
                    guard let percent = progress.fraction.map({ Int($0 * 100) }) else { return }
                    Task { @MainActor [weak self] in
                        // Late reports of an upload that is over say nothing.
                        guard let self, uploadNote != nil else { return }
                        // "Sent" bytes may still sit in the send buffer: at the end there is no percentage to claim.
                        uploadNote = percent < 100 ? "Uploading \(subject)… \(percent)%" : "Uploading \(subject)…"
                    }
                }
                if let image { outgoing[localID]?.uploaded[key] = image } else { lacksImageRoute = true }
                return
            } catch DashboardError.unreachable(_) where attempt < 2 {
                attempt += 1
                try await sleep(.seconds(attempt * 2))
            }
        }
    }

    /// Hands the session what was uploaded, and sends what has to go over the socket.
    private func attach(_ message: OutgoingMessage, runtimeID: String, into staged: inout Staged) async throws {
        let uploaded = outgoing[message.localID]?.uploaded ?? [:]
        func picture(_ data: Data, key: String, name: String) async throws -> String {
            if let image = uploaded[key] {
                try await gateway.attachUploadedImage(runtimeID: runtimeID, path: image.path, mime: image.mime)
                return image.path
            }
            // No HTTP route: one frame over the socket, so it has to be small.
            let fitted = await AttachmentLoader.fittingSocket(
                PendingAttachment(kind: .image, data: data, filename: name, mimeType: "image/jpeg")
            )
            return try await gateway.attachImage(runtimeID: runtimeID, data: fitted.data, filename: fitted.filename).path
        }
        for (index, attachment) in message.attachments.enumerated() {
            staged.step = (.upload, index + 1)
            switch attachment.kind {
            case .image:
                staged.images.append(try await picture(attachment.data, key: attachment.id.uuidString, name: attachment.filename))
            case .file:
                let file = try await gateway.attachFile(
                    runtimeID: runtimeID, data: attachment.data, mimeType: attachment.mimeType, filename: attachment.filename
                )
                staged.refs.append(file.refText)
            }
        }
        for (index, old) in staged.rewound.enumerated() {
            staged.step = (.upload, index + 1)
            staged.images.append(try await picture(old.data, key: old.key, name: old.name))
        }
        if case let .rewind(plan) = message.route { staged.refs.append(contentsOf: plan.fileRefs) }
        staged.step = nil
    }

    /// `nil` for a message without pictures or files (and for a delivery that was called off).
    private static func uploadFailure(
        of message: OutgoingMessage, step: (stage: UploadFailure.Stage, number: Int)?, error: any Error
    ) -> UploadFailure? {
        var items = message.attachments.map { UploadFailure.Item(type: $0.mimeType, bytes: $0.data.count) }
        if case let .rewind(plan) = message.route {
            items += plan.pictures.map { UploadFailure.Item(type: "image", bytes: $0.localPreview?.count) }
        }
        guard !items.isEmpty, !(error is CancellationError) else { return nil }
        return UploadFailure(stage: step?.stage ?? .send, failed: step?.number, items: items, error: error)
    }

    /// The delivery ended in `error`: what was staged on the host goes, a rewind is undone, any other message shows as not
    /// delivered with Retry (back in the composer instead when the chat is closed). A submit that ended without an answer may have reached the
    /// server: the message is marked, and sending it again asks the stored tail first (`storedCopy`).
    private func deliveryFailed(
        _ message: OutgoingMessage,
        error: any Error,
        failure: UploadFailure?,
        runtimeID: String?,
        stagedImages: [String],
        submitted: Bool
    ) async {
        if let runtimeID {
            for path in stagedImages { try? await gateway.detachImage(runtimeID: runtimeID, path: path) }
        }
        if case let .rewind(plan) = message.route {
            rewindFailed(message, plan: plan, error: error, failure: failure)
            return
        }
        if submitted, Self.mayHaveReachedServer(error) { outgoing[message.localID]?.maybeSent = true }
        updateTranscript { $0.updateDelivery(of: message.localID, to: .failed(failure?.message ?? ErrorText.describe(error))) }
        // "Not delivered" under the bubble does not say why; for a picture or file the reason is said once.
        if let failure { errorMessage = failure.message }
        if isClosed { restoreUndeliveredToDraft() }
        saveDraftKeepingStored()
        transcriptDidChange()
    }

    /// Submits by the message's route. A steer that finds no running turn (it ended meanwhile) is sent as an ordinary
    /// message instead: nothing is lost and no turn is interrupted.
    private func submit(_ message: OutgoingMessage, text: String, runtimeID: String) async throws -> SubmitReceipt {
        switch message.route {
        case .submit:
            return try await gateway.submit(runtimeID: runtimeID, text: text, origin: message.origin, submissionID: message.submissionID)
        case .steer:
            switch try await gateway.steer(runtimeID: runtimeID, text: text) {
            case .queued: return SubmitReceipt(status: .steered, userRowID: nil)
            case .rejected:
                return try await gateway.submit(
                    runtimeID: runtimeID, text: text, origin: .typed, submissionID: message.submissionID
                )
            }
        case let .rewind(plan):
            return try await gateway.submit(
                runtimeID: runtimeID, text: text, truncating: plan.truncation, submissionID: message.submissionID
            )
        }
    }

    /// The row shows how the server took it: queued, waiting for the running turn to take it in (steering), or plainly sent.
    private func record(_ receipt: SubmitReceipt, for message: OutgoingMessage) {
        let now = now()
        switch receipt.status {
        case .streaming:
            updateTranscript { $0.updateDelivery(of: message.localID, to: .sent) }
        case .queued:
            updateTranscript { $0.updateDelivery(of: message.localID, to: .queued) }
        case .steered:
            updateTranscript { $0.acceptMidTurnMessage(id: message.localID, as: .steering, at: now) }
        }
    }

    /// The live session; resumes it (it may still be attaching: the request is shared) or creates it (new chat, first
    /// bot message) exactly once even when sends overlap.
    func ensureSession() async throws -> LiveSession {
        if let runtime { return runtime }
        beginHolding()
        defer { endHolding() }
        if let stored = storedSessionID { return try await resume(stored) }
        if let creationTask { return try await creationTask.value }
        let task = Task { () throws -> LiveSession in
            let live = try await self.createSession()
            self.adopt(live)
            if let branch = live.branch { self.workspace.update(branch: branch) }
            self.hasLoadedHistory = true // a session created here has nothing stored to load; a later reattach just refreshes
            self.context.sessionCreated()
            self.context.ownSession(live.storedID)
            return live
        }
        creationTask = task
        defer { creationTask = nil }
        return try await task.value
    }

    private func createSession() async throws -> LiveSession {
        switch target {
        case let .bot(bot):
            return try await gateway.createSession(
                profile: bot.name, title: Self.botChatTitle, hidden: true, overrides: modelControls.overrides
            )
        case let .newChat(profile, _, workspace):
            var overrides = modelControls.overrides
            overrides.cwd = workspace?.cwd
            return try await gateway.createSession(profile: profile, title: nil, hidden: false, overrides: overrides)
        case let .session(summary):
            return try await gateway.resumeSession(storedID: summary.id, profile: summary.profile)
        }
    }

    /// The attachment itself (the viewer and the bubble downsample an image as needed; a document keeps its bytes for Quick Look).
    nonisolated static func preview(of attachment: PendingAttachment) -> MessageAttachment {
        MessageAttachment(
            kind: attachment.kind == .image ? .image : .file,
            path: "local:\(attachment.id.uuidString)",
            name: attachment.filename,
            // A picture always; a document too (up to 20 MB), so its chip can open Quick Look before the host copy is read.
            localPreview: attachment.kind == .image || attachment.data.count <= 20_000_000 ? attachment.data : nil
        )
    }

    /// Interrupts the running turn. Stopping also pauses the queue (it resumes with the next send or the Resume button).
    func stop() {
        guard runtime != nil || storedSessionID != nil || creationTask != nil else { return }
        if !controls.queue.isEmpty { controls.isQueuePaused = true }
        Task { [weak self] in
            guard let self else { return }
            do {
                // After a reconnect the runtime is resumed again first (shared with the attach that may be running).
                let live = try await ensureSession()
                try await gateway.interrupt(runtimeID: live.runtimeID)
            } catch {
                errorMessage = ErrorText.describe(error)
            }
        }
    }
}

extension ChatViewModel {
    func userMessage(id: String) -> UserMessage? {
        for item in transcript.items {
            if case let .user(message) = item, message.id == id { return message }
        }
        return nil
    }
}
