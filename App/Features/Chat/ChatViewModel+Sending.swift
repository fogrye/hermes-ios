import Foundation
import HermesChat
import HermesCore

/// Sending: the message shows at once, delivery (session open, uploads, submit) continues in the background.
extension ChatViewModel {
    /// Sends the composer's draft and attachments.
    func send() {
        guard let content = composer.takeContent() else { return }
        composer.haptics.send()
        let message = OutgoingMessage(localID: "local-\(UUID().uuidString)", text: content.text, attachments: content.attachments)
        outgoing[message.localID] = message
        let preview = message.attachments.map(Self.preview(of:))
        updateTranscript { $0.appendLocalUserMessage(id: message.localID, text: message.text, attachments: preview, at: now()) }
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

    /// Resends the last user message after a failed turn (text only; attachments were already sent).
    func retryLastTurn() {
        let lastUserText = transcript.items.reversed().lazy.compactMap { item -> String? in
            if case let .user(message) = item { return message.text }
            return nil
        }.first
        guard let text = lastUserText, !text.isEmpty else { return }
        let message = OutgoingMessage(localID: "local-\(UUID().uuidString)", text: text, attachments: [])
        outgoing[message.localID] = message
        updateTranscript { $0.appendLocalUserMessage(id: message.localID, text: text, attachments: [], at: now()) }
        sendCount += 1
        transcriptDidChange()
        enqueueDelivery(message)
    }

    private func enqueueDelivery(_ message: OutgoingMessage) {
        let previous = deliveryChain
        deliveryChain = Task { [weak self] in
            await previous?.value
            await self?.deliver(message)
        }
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
            var text = ([message.text] + refs).filter { !$0.isEmpty }.joined(separator: "\n\n")
            if text.isEmpty, !stagedImages.isEmpty { text = Self.imageOnlyPrompt }
            let eventsBefore = eventCount
            let receipt = try await gateway.submit(runtimeID: live.runtimeID, text: text)
            outgoing[message.localID] = nil
            updateTranscript { $0.updateDelivery(of: message.localID, to: receipt.status == .queued ? .queued : .sent) }
            if holdDepth > 0, receipt.status != .queued, let sent = userMessage(id: message.localID) {
                sentDuringAttach.append((sent, receipt.userRowID))
            }
            if receipt.status != .queued, eventCount == eventsBefore, !transcript.isRunning {
                updateTranscript { $0.setRunning(true, at: now()) }
            }
            transcriptDidChange()
        } catch {
            if let runtimeID {
                for path in stagedImages { try? await gateway.detachImage(runtimeID: runtimeID, path: path) }
            }
            updateTranscript { $0.updateDelivery(of: message.localID, to: .failed(ChatErrorText.describe(error))) }
            composer.restore(text: message.text, attachments: message.attachments)
            saveDraftKeepingStored()
            transcriptDidChange()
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
            self.onSessionCreated?(live.storedID)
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
        case let .newChat(profile):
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

    /// Interrupts the running turn.
    func stop() {
        guard let runtime else { return }
        Task { [weak self, gateway] in
            do {
                try await gateway.interrupt(runtimeID: runtime.runtimeID)
            } catch {
                self?.errorMessage = ChatErrorText.describe(error)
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
