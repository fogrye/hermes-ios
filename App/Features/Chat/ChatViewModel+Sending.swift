import Foundation
import HermesChat
import HermesCore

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

    /// The message shows at once as the newest user row (the view anchors it at the top); delivery follows in order.
    /// `preview` replaces the attachment thumbnails (a rewound message keeps the ones it already has on the host).
    func show(_ message: OutgoingMessage, preview: [MessageAttachment]? = nil) {
        outgoing[message.localID] = message
        animateNewRows()
        let thumbnails = preview ?? message.attachments.map(Self.preview(of:))
        let shown = message.displayText ?? message.text
        updateTranscript { $0.appendLocalUserMessage(id: message.localID, text: shown, attachments: thumbnails, at: now()) }
        sendCount += 1
        transcriptDidChange()
        enqueueDelivery(message)
    }

    /// Resends a message whose delivery failed.
    func retry(messageID: String) {
        guard let message = outgoing[messageID], transcript.items.contains(where: {
            if case let .user(user) = $0, user.id == messageID, case .failed = user.delivery { return true }
            return false
        }) else { return }
        composer.discardRestored(text: message.text, attachments: message.attachments)
        updateTranscript { $0.updateDelivery(of: messageID, to: .sending) }
        transcriptDidChange()
        enqueueDelivery(message)
    }

    private func enqueueDelivery(_ message: OutgoingMessage) {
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
        var stagedImages: [String] = []
        var runtimeID: String?
        do {
            let live = try await ensureSession()
            runtimeID = live.runtimeID
            var refs: [String] = []
            for attachment in message.attachments {
                switch attachment.kind {
                case .image:
                    let image = try await gateway.attachImage(
                        runtimeID: live.runtimeID, data: attachment.data, filename: attachment.filename
                    )
                    stagedImages.append(image.path)
                case .file:
                    let file = try await gateway.attachFile(
                        runtimeID: live.runtimeID, data: attachment.data, mimeType: attachment.mimeType, filename: attachment.filename
                    )
                    refs.append(file.refText)
                }
            }
            if case let .rewind(plan) = message.route {
                for path in plan.hostImagePaths {
                    try await gateway.attachHostImage(runtimeID: live.runtimeID, path: path)
                    stagedImages.append(path)
                }
                refs.append(contentsOf: plan.fileRefs)
            }
            var text = ([promptText(for: message)] + refs).filter { !$0.isEmpty }.joined(separator: "\n\n")
            if text.isEmpty, !stagedImages.isEmpty { text = Self.imageOnlyPrompt }
            let eventsBefore = eventCount
            let receipt = try await submit(message, text: text, runtimeID: live.runtimeID)
            outgoing[message.localID] = nil
            if let rowID = receipt.userRowID { controls.books.userRowIDs[message.localID] = rowID }
            if case .rewind = message.route { rewindSucceeded(localID: message.localID) }
            record(receipt, for: message)
            if let rowID = receipt.userRowID {
                // The history will show this message as `row-N`; the row keeps the view it has now.
                keepRowIdentity("row-\(rowID)", of: message.localID)
            }
            let inTurn = receipt.status == .steered || receipt.status == .redirected
            if attachBuffer.isHolding, receipt.status != .queued, !inTurn, let sent = userMessage(id: message.localID) {
                attachBuffer.sent.append(.init(message: sent, rowID: receipt.userRowID))
            }
            if receipt.status != .queued, !inTurn, eventCount == eventsBefore, !transcript.isRunning {
                updateTranscript { $0.setRunning(true, at: now()) }
            }
            transcriptDidChange()
        } catch {
            if let runtimeID {
                for path in stagedImages { try? await gateway.detachImage(runtimeID: runtimeID, path: path) }
            }
            if case let .rewind(plan) = message.route {
                rewindFailed(message, plan: plan, error: error)
                return
            }
            updateTranscript { $0.updateDelivery(of: message.localID, to: .failed(ErrorText.describe(error))) }
            composer.restore(text: message.text, attachments: message.attachments)
            saveDraftKeepingStored()
            transcriptDidChange()
        }
    }

    /// Submits by the message's route. A steer or redirect that finds no running turn (it ended meanwhile) is sent as an
    /// ordinary message instead: nothing is lost and no turn is interrupted.
    private func submit(_ message: OutgoingMessage, text: String, runtimeID: String) async throws -> SubmitReceipt {
        switch message.route {
        case .submit:
            return try await gateway.submit(runtimeID: runtimeID, text: text)
        case .steer:
            switch try await gateway.steer(runtimeID: runtimeID, text: text) {
            case .queued, .redirected: return SubmitReceipt(status: .steered, userRowID: nil)
            case .rejected: return try await gateway.submit(runtimeID: runtimeID, text: text)
            }
        case .redirect:
            switch try await gateway.redirect(runtimeID: runtimeID, text: text) {
            case .redirected: return SubmitReceipt(status: .redirected, userRowID: nil)
            case .queued: return SubmitReceipt(status: .queued, userRowID: nil)
            case .rejected: return try await gateway.submit(runtimeID: runtimeID, text: text)
            }
        case let .rewind(plan):
            return try await gateway.submit(runtimeID: runtimeID, text: text, truncating: plan.truncation)
        }
    }

    /// The row shows how the server took it: queued, steered into the turn, redirecting it, or plainly sent.
    private func record(_ receipt: SubmitReceipt, for message: OutgoingMessage) {
        let now = now()
        switch receipt.status {
        case .streaming:
            updateTranscript { $0.updateDelivery(of: message.localID, to: .sent) }
        case .queued:
            updateTranscript { $0.updateDelivery(of: message.localID, to: .queued) }
        case .steered:
            updateTranscript { $0.acceptMidTurnMessage(id: message.localID, as: .steered, at: now) }
        case .redirected:
            updateTranscript { $0.acceptMidTurnMessage(id: message.localID, as: .redirected, at: now) }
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
            self.hasLoadedHistory = true // a session created here has nothing stored to load; a later reattach just refreshes
            self.context.sessionCreated()
            return live
        }
        creationTask = task
        defer { creationTask = nil }
        return try await task.value
    }

    private func createSession() async throws -> LiveSession {
        switch target {
        case let .bot(bot):
            try await gateway.createSession(
                profile: bot.name, title: Self.botChatTitle, hidden: true, overrides: modelControls.overrides
            )
        case let .newChat(profile, _):
            try await gateway.createSession(profile: profile, title: nil, hidden: false, overrides: modelControls.overrides)
        case let .session(summary):
            try await gateway.resumeSession(storedID: summary.id, profile: summary.profile)
        }
    }

    /// The image itself (the viewer and the bubble downsample it as needed); files have nothing to preview.
    nonisolated static func preview(of attachment: PendingAttachment) -> MessageAttachment {
        MessageAttachment(
            kind: attachment.kind == .image ? .image : .file,
            path: "local:\(attachment.id.uuidString)",
            name: attachment.filename,
            localPreview: attachment.kind == .image ? attachment.data : nil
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
