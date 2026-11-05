import Foundation
import HermesChat
import HermesCore
import Observation

/// A user message on its way to the server (kept so a failed send can be retried without losing anything).
nonisolated struct OutgoingMessage: Equatable {
    var localID: String
    var text: String
    var attachments: [PendingAttachment]
}

/// State and intents of one chat screen: opens the session, streams the transcript, sends messages.
@Observable
final class ChatViewModel {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    /// Sent when a message has attachments but no text (matches Hermes Desktop).
    nonisolated static let imageOnlyPrompt = "What do you see in this image?"
    nonisolated static let botChatTitle = "Bot Chat"

    // MARK: Observable state

    let target: ChatTarget
    let composer: ComposerViewModel
    let images: MediaImageLoader

    private(set) var phase: Phase = .loading
    private(set) var transcript = ChatTranscript()
    private(set) var title: String
    /// Model name from `session.info` / the session result.
    private(set) var model: String?
    private(set) var isPinned: Bool
    private(set) var connection: GatewayConnectionState = .connecting
    private(set) var storedSessionID: String?
    private(set) var expandedIDs: Set<String> = []
    private(set) var answeringRequestIDs: Set<String> = []
    /// Bumped on every user send (the view scrolls to the bottom).
    private(set) var sendCount = 0
    /// One-shot error text for a toast (set by failed actions).
    var errorMessage: String?

    /// Called once with the stored session id when this chat creates its session (new chat / first bot message).
    var onSessionCreated: ((String) -> Void)?

    private(set) var allRows: [ChatRow] = []

    // MARK: Dependencies

    @ObservationIgnored private let dashboard: any DashboardServicing
    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let coalescingInterval: Duration

    // MARK: Internal state

    @ObservationIgnored private var runtime: LiveSession?
    @ObservationIgnored private var sessionTask: Task<LiveSession, any Error>?
    @ObservationIgnored private var deliveryChain: Task<Void, Never>?
    @ObservationIgnored private var pendingEvents: [GatewayEvent] = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var outgoing: [String: OutgoingMessage] = [:]
    @ObservationIgnored private var answered: [AnsweredRequest] = []
    @ObservationIgnored private var eventCount = 0
    @ObservationIgnored private var needsAttach = true
    /// > 0 while a resume/create/history load is in flight: events wait in `heldEvents` until the runtime id is adopted.
    @ObservationIgnored private var holdDepth = 0
    @ObservationIgnored private var heldEvents: [GatewayEvent] = []
    nonisolated private static let heldEventLimit = 5_000
    @ObservationIgnored private var hasLoadedHistory = false
    @ObservationIgnored private var untitled: String

    init(
        target: ChatTarget,
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        preferences: Preferences,
        makeRecorder: @escaping () -> any VoiceRecording,
        makeTranscriber: @escaping () -> any SpeechTranscribing,
        haptics: ComposerHaptics = .live,
        sleep: @escaping Sleep = Sleeper.real,
        coalescingInterval: Duration = .milliseconds(33),
        now: @escaping () -> Date = Date.init
    ) {
        self.target = target
        self.dashboard = dashboard
        self.gateway = gateway
        self.preferences = preferences
        self.sleep = sleep
        self.coalescingInterval = coalescingInterval
        self.now = now
        composer = ComposerViewModel(makeRecorder: makeRecorder, makeTranscriber: makeTranscriber, haptics: haptics)
        images = MediaImageLoader(dashboard: dashboard)

        switch target {
        case let .session(summary):
            untitled = "Untitled session"
            title = summary.title ?? untitled
            isPinned = summary.pinned
            model = summary.model
            storedSessionID = summary.id
        case .newChat:
            untitled = "New chat"
            title = untitled
            isPinned = false
        case let .bot(bot):
            untitled = bot.title
            title = bot.title
            isPinned = false
            model = bot.model
            storedSessionID = bot.canonicalSession?.id
        }
    }

    // MARK: Derived state

    var isRunning: Bool { transcript.isRunning }

    /// Rows after applying the "show reasoning" / "show tool activity" preferences (failed tools always show).
    var rows: [ChatRow] {
        let showReasoning = preferences.showReasoning
        let showTools = preferences.showToolActivity
        if showReasoning, showTools { return allRows }
        return allRows.compactMap { row in
            switch row {
            case .reasoning where !showReasoning:
                return nil
            case let .tools(id, tools) where !showTools:
                let failed = tools.filter { $0.status == .failed }
                return failed.isEmpty ? nil : .tools(id: id, failed)
            default:
                return row
            }
        }
    }

    /// The status line (shimmering "Thinking" + timer) shows while a turn runs and nothing else shows progress.
    var showsStatusLine: Bool {
        guard transcript.isRunning, transcript.pendingRequests.isEmpty else { return false }
        switch transcript.items.last {
        case let .reasoning(block)? where block.isStreaming && preferences.showReasoning: return false
        case let .tool(tool)? where tool.status == .running && preferences.showToolActivity: return false
        case let .assistant(message)? where message.isStreaming && !message.text.isEmpty: return false
        default: return true
        }
    }

    var statusLabel: String {
        let text = transcript.statusText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "Thinking" : text
    }

    /// Model name without the provider prefix ("anthropic/claude-opus-4.6" → "claude-opus-4.6").
    var modelSubtitle: String? {
        guard let model, !model.isEmpty else { return nil }
        return model.split(separator: "/").last.map(String.init) ?? model
    }

    var isReconnecting: Bool {
        switch connection {
        case .reconnecting, .disconnected: true
        case .connecting, .connected, .failed: false
        }
    }

    /// Rename / pin / delete need a stored session; bot chats are managed from the Bots tab.
    var canManageSession: Bool {
        if case .bot = target { return false }
        return storedSessionID != nil
    }

    func isExpanded(_ id: String) -> Bool { expandedIDs.contains(id) }

    func toggleExpanded(_ id: String) {
        if !expandedIDs.insert(id).inserted { expandedIDs.remove(id) }
    }

    // MARK: Lifecycle

    /// Runs for as long as the chat screen is visible: subscribes to the gateway and keeps the transcript live.
    /// Cancel the surrounding task (SwiftUI `.task`) to stop.
    func run() async {
        let events = gateway.events()
        let requests = gateway.serverRequests()
        let states = gateway.connectionStates()
        needsAttach = true
        async let eventLoop: Void = consume(events)
        async let requestLoop: Void = consume(requests)
        async let stateLoop: Void = consume(states)
        _ = await (eventLoop, requestLoop, stateLoop)
        flush()
    }

    /// Retries opening after a failure.
    func reload() async {
        await attach()
    }

    private func consume(_ events: AsyncStream<GatewayEvent>) async {
        for await event in events { receive(event) }
    }

    private func consume(_ requests: AsyncStream<ServerRequest>) async {
        for await request in requests {
            guard let runtime, request.sessionID == nil || request.sessionID == runtime.runtimeID else { continue }
            transcript.receive(request)
            transcriptDidChange()
        }
    }

    private func consume(_ states: AsyncStream<GatewayConnectionState>) async {
        for await state in states {
            connection = state
            composer.isReconnecting = isReconnecting
            switch state {
            case .connected:
                guard needsAttach else { continue }
                needsAttach = false
                await attach()
            case .reconnecting, .disconnected:
                needsAttach = true
            case let .failed(reason):
                needsAttach = true
                errorMessage = reason
            case .connecting:
                break
            }
        }
    }

    /// Resumes the session on the (re)connected socket and loads the stored transcript.
    private func attach() async {
        guard let stored = storedSessionID else {
            // New chat / bot without a Bot Chat yet: the session is created on the first send.
            phase = .ready
            return
        }
        beginHolding()
        defer { endHolding() }
        if !hasLoadedHistory { phase = .loading }
        do {
            let live = try await gateway.resumeSession(storedID: stored, profile: target.profile)
            adopt(live)
            let rows = try await dashboard.messages(sessionID: live.storedID, profile: target.profile)
            if hasLoadedHistory {
                transcript.replaceHistory(rows)
            } else {
                transcript = ChatTranscript(history: rows)
                hasLoadedHistory = true
            }
            transcript.setRunning(live.running, at: now())
            syncOpenRequests(live)
            phase = .ready
            transcriptDidChange()
        } catch is CancellationError {
            return
        } catch {
            if hasLoadedHistory {
                phase = .ready
                errorMessage = ChatErrorText.describe(error)
            } else {
                phase = .failed(ChatErrorText.describe(error))
            }
        }
    }

    private func adopt(_ live: LiveSession) {
        runtime = live
        storedSessionID = live.storedID
        if let liveModel = live.model, !liveModel.isEmpty { model = liveModel }
    }

    /// The server's open approval/clarify requests are the truth after a resume: drop cards it no longer waits for.
    private func syncOpenRequests(_ live: LiveSession) {
        let open = live.openRequests
        for pending in transcript.pendingRequests where !open.contains(where: { $0.id == pending.id }) {
            transcript.resolveRequest(id: pending.id)
        }
        for request in open { transcript.receive(request) }
        transcriptDidChange()
    }

    // MARK: Events

    private func receive(_ event: GatewayEvent) {
        switch event.kind {
        case let .requestCancelled(requestID):
            resolve(requestID: requestID)
            return
        case let .approvalCancelled(requestIDs):
            if event.sessionID == nil || event.sessionID == runtime?.runtimeID { resolveApprovals(queueIDs: requestIDs) }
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

    /// Starts buffering gateway events (their runtime id may not be known yet, or history is being replaced).
    private func beginHolding() {
        holdDepth += 1
    }

    /// Stops buffering; once nothing else holds, events of the adopted runtime session are applied in order.
    private func endHolding() {
        holdDepth -= 1
        guard holdDepth == 0 else { return }
        let held = heldEvents
        heldEvents = []
        for event in held { accept(event) }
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

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self, sleep, coalescingInterval] in
            try? await sleep(coalescingInterval)
            self?.flush()
        }
    }

    /// Applies buffered events in one synchronous pass so SwiftUI renders once per batch.
    private func flush() {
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
        guard transcript.pendingRequests.contains(where: { $0.id == requestID }) else { return }
        transcript.resolveRequest(id: requestID)
        transcriptDidChange()
    }

    /// `approval.cancelled` lists the approval queue's own ids; an empty list withdraws every pending approval.
    private func resolveApprovals(queueIDs: [String]) {
        let doomed = transcript.pendingRequests.compactMap { request -> String? in
            guard case let .approval(approval) = request else { return nil }
            if queueIDs.isEmpty || queueIDs.contains(approval.id) || approval.approvalRequestID.map(queueIDs.contains) == true {
                return approval.id
            }
            return nil
        }
        guard !doomed.isEmpty else { return }
        doomed.forEach { transcript.resolveRequest(id: $0) }
        transcriptDidChange()
    }

    private func transcriptDidChange() {
        allRows = ChatRow.build(items: transcript.items, answered: answered, requests: transcript.pendingRequests)
        composer.isTurnRunning = transcript.isRunning
        composer.hasConversation = transcript.items.contains { if case .user = $0 { true } else { false } }
    }

    // MARK: Sending

    /// Sends the composer's draft and attachments. The message appears at once; delivery continues in the background.
    func send() {
        guard let content = composer.takeContent() else { return }
        composer.haptics.send()
        let message = OutgoingMessage(localID: "local-\(UUID().uuidString)", text: content.text, attachments: content.attachments)
        outgoing[message.localID] = message
        transcript.appendLocalUserMessage(
            id: message.localID, text: message.text, attachments: message.attachments.map(Self.preview(of:)), at: now()
        )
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
        transcript.updateDelivery(of: messageID, to: .sending)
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
        transcript.appendLocalUserMessage(id: message.localID, text: text, attachments: [], at: now())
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
                    let image = try await gateway.attachImage(runtimeID: live.runtimeID, data: attachment.data, filename: attachment.filename)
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
            transcript.updateDelivery(of: message.localID, to: receipt.status == .queued ? .queued : .sent)
            if receipt.status != .queued, eventCount == eventsBefore, !transcript.isRunning {
                transcript.setRunning(true, at: now())
            }
            transcriptDidChange()
        } catch {
            if let runtimeID {
                for path in stagedImages { try? await gateway.detachImage(runtimeID: runtimeID, path: path) }
            }
            transcript.updateDelivery(of: message.localID, to: .failed(ChatErrorText.describe(error)))
            composer.restore(text: message.text, attachments: message.attachments)
            transcriptDidChange()
        }
    }

    /// The live session; creates (new chat, first bot message) or resumes it exactly once even when sends overlap.
    private func ensureSession() async throws -> LiveSession {
        if let runtime { return runtime }
        if let sessionTask { return try await sessionTask.value }
        let task = Task { try await self.openSession() }
        sessionTask = task
        defer { sessionTask = nil }
        return try await task.value
    }

    private func openSession() async throws -> LiveSession {
        beginHolding()
        defer { endHolding() }
        if let stored = storedSessionID {
            let live = try await gateway.resumeSession(storedID: stored, profile: target.profile)
            adopt(live)
            syncOpenRequests(live)
            return live
        }
        let live: LiveSession
        switch target {
        case let .bot(bot):
            live = try await gateway.createSession(profile: bot.name, title: Self.botChatTitle, hidden: true)
        case let .newChat(profile):
            live = try await gateway.createSession(profile: profile, title: nil, hidden: false)
        case let .session(summary):
            live = try await gateway.resumeSession(storedID: summary.id, profile: summary.profile)
        }
        adopt(live)
        onSessionCreated?(live.storedID)
        return live
    }

    nonisolated private static func preview(of attachment: PendingAttachment) -> MessageAttachment {
        MessageAttachment(
            kind: attachment.kind == .image ? .image : .file,
            path: "local:\(attachment.id.uuidString)",
            name: attachment.filename,
            localPreview: attachment.kind == .image ? (attachment.thumbnail ?? attachment.data) : nil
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

    // MARK: Server requests

    func answer(_ request: ApprovalRequest, choice: ApprovalChoice) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, choice: choice)
                self?.finishAnswering(request.id, symbol: choice == .deny ? "xmark.circle" : "checkmark.circle", text: Self.summary(of: choice))
            } catch {
                self?.failAnswering(request.id, error)
            }
        }
    }

    func answer(_ request: ClarifyRequest, answers: [String: String]?) {
        guard answeringRequestIDs.insert(request.id).inserted else { return }
        Task { [weak self, gateway] in
            do {
                try await gateway.answer(request, answers: answers)
                self?.finishAnswering(
                    request.id, symbol: answers == nil ? "forward.circle" : "checkmark.circle", text: answers == nil ? "Skipped" : "Answered"
                )
            } catch {
                self?.failAnswering(request.id, error)
            }
        }
    }

    private func finishAnswering(_ id: String, symbol: String, text: String) {
        answeringRequestIDs.remove(id)
        answered.append(AnsweredRequest(id: id, afterItemID: transcript.items.last?.id, symbol: symbol, text: text))
        transcript.resolveRequest(id: id)
        transcriptDidChange()
    }

    private func failAnswering(_ id: String, _ error: any Error) {
        answeringRequestIDs.remove(id)
        errorMessage = ChatErrorText.describe(error)
    }

    nonisolated static func summary(of choice: ApprovalChoice) -> String {
        switch choice {
        case .once: "Allowed once"
        case .session: "Allowed for this session"
        case .always: "Always allowed"
        case .deny: "Denied"
        }
    }

    // MARK: Session management

    func rename(to newTitle: String) async {
        guard let stored = storedSessionID else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await dashboard.rename(sessionID: stored, title: trimmed.isEmpty ? nil : trimmed, profile: target.profile)
            title = trimmed.isEmpty ? untitled : trimmed
        } catch {
            errorMessage = "Rename failed. \(ChatErrorText.describe(error))"
        }
    }

    func togglePinned() async {
        guard let stored = storedSessionID else { return }
        let pinned = !isPinned
        do {
            try await dashboard.setPinned(pinned, sessionID: stored, profile: target.profile)
            isPinned = pinned
        } catch {
            errorMessage = "\(pinned ? "Pin" : "Unpin") failed. \(ChatErrorText.describe(error))"
        }
    }

    /// Deletes the session; `true` when it is gone and the screen should close.
    func delete() async -> Bool {
        guard let stored = storedSessionID else { return false }
        do {
            try await dashboard.deleteSession(sessionID: stored, profile: target.profile)
            return true
        } catch {
            errorMessage = "Delete failed. \(ChatErrorText.describe(error))"
            return false
        }
    }
}

/// User-facing text for transport errors.
enum ChatErrorText {
    nonisolated static func describe(_ error: any Error) -> String {
        switch error {
        case let error as GatewayError:
            switch error {
            case .notConnected, .closed: return "Not connected to Hermes."
            case .timeout: return "Hermes didn't respond in time."
            case let .rpc(_, message): return message
            case .decoding: return "Hermes sent an unexpected response."
            }
        case let error as DashboardError:
            switch error {
            case let .http(_, detail): return detail ?? "The request failed."
            case .unreachable: return "Hermes can't be reached."
            case .notFound: return "That session no longer exists."
            case .decoding: return "Hermes sent an unexpected response."
            case let .conflict(message), let .transcriptionUnavailable(message): return message
            }
        case let error as AuthError where error == .sessionExpired:
            return "Your session expired. Sign in again."
        default:
            return "Something went wrong."
        }
    }
}
