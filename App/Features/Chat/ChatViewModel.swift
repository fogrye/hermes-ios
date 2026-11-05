import Foundation
import HermesChat
import HermesCore
import Observation
import os

/// A user message on its way to the server (kept so a failed send can be retried without losing anything).
nonisolated struct OutgoingMessage: Equatable {
    var localID: String
    var text: String
    var attachments: [PendingAttachment]
}

/// State and intents of one chat screen: opens the session, streams the transcript, sends messages.
///
/// The type is split over several files (`+Events`, `+Sending`, `+Requests`, `+Session`); the stored state they share
/// is declared here without `private` for that reason.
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
    nonisolated static let heldEventLimit = 5_000
    nonisolated private static let log = Logger(subsystem: "xyz.kuvshynov.hermes", category: "chat")

    // MARK: Observable state

    let target: ChatTarget
    let composer: ComposerViewModel
    let images: MediaImageLoader
    /// Model, reasoning level and speed of this chat (the composer's pills and picker).
    let modelControls: ModelControls

    private(set) var phase: Phase
    private(set) var transcript = ChatTranscript()
    var title: String
    /// Model name from `session.info` / the session result.
    var model: String?
    var isPinned: Bool
    private(set) var connection: GatewayConnectionState = .connecting
    private(set) var storedSessionID: String?
    private(set) var expandedIDs: Set<String> = []
    var answeringRequestIDs: Set<String> = []
    /// Bumped on every user send (the view scrolls to the bottom).
    var sendCount = 0
    /// One-shot error text for a toast (set by failed actions).
    var errorMessage: String?

    /// Called once with the stored session id when this chat creates its session (new chat / first bot message).
    var onSessionCreated: ((String) -> Void)?
    /// The account's local pins (`makeChatViewModel`): pinning from the chat goes through the same store as the list.
    @ObservationIgnored var pinStore: LocalPinStore?
    /// Called with the stored transcript each time it was fetched from the server (feeds the transcript cache).
    @ObservationIgnored var onHistoryLoaded: ((_ storedID: String, _ rows: [RawMessage]) -> Void)?
    /// Called when the screen goes away after live events changed the chat: the cached copy is out of date.
    @ObservationIgnored var onHistoryStale: ((_ storedID: String) -> Void)?
    /// Called with the server's open approval/clarify requests of the session after each `session.resume`.
    @ObservationIgnored var onOpenRequests: ((_ runtimeID: String, _ storedID: String, _ open: [ServerRequest]) -> Void)?
    /// Called when an approval/clarify request of this chat was answered.
    @ObservationIgnored var onRequestAnswered: ((_ requestID: String) -> Void)?

    private(set) var allRows: [ChatRow] = []
    /// Rows that appeared after the chat was loaded (they fade in; rows of the loaded history just appear).
    private(set) var freshRowIDs: Set<String> = []
    /// First row of the rendered window (see `TranscriptWindow`); fixed once the chat has loaded so streaming appends
    /// extend the window instead of sliding it, and moved earlier only by `showEarlier()`. Resets with a new chat open.
    private(set) var windowAnchorID: String?

    // MARK: Dependencies and internal state (shared with the extensions)

    @ObservationIgnored let dashboard: any DashboardServicing
    @ObservationIgnored let gateway: any GatewayServicing
    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored let drafts: ChatDraftStore
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored let sleep: Sleep
    @ObservationIgnored let coalescingInterval: Duration

    @ObservationIgnored private(set) var runtime: LiveSession?
    /// The one in-flight `session.resume` (reconnect attach and a send racing it share it).
    @ObservationIgnored var resumeTask: Task<LiveSession, any Error>?
    /// The one in-flight `session.create` (overlapping first sends create a single session).
    @ObservationIgnored var creationTask: Task<LiveSession, any Error>?
    @ObservationIgnored var deliveryChain: Task<Void, Never>?
    @ObservationIgnored var pendingEvents: [GatewayEvent] = []
    @ObservationIgnored var flushTask: Task<Void, Never>?
    @ObservationIgnored var outgoing: [String: OutgoingMessage] = [:]
    @ObservationIgnored var answered: [AnsweredRequest] = []
    @ObservationIgnored var eventCount = 0
    @ObservationIgnored var needsAttach = true
    /// > 0 while a resume/create/history load is in flight: events and requests wait until the runtime id is adopted.
    @ObservationIgnored var holdDepth = 0
    @ObservationIgnored var heldEvents: [GatewayEvent] = []
    @ObservationIgnored var heldRequests: [ServerRequest] = []
    /// Messages whose submit succeeded while the history was being fetched: the fetch may predate them on the server.
    @ObservationIgnored var sentDuringAttach: [(message: UserMessage, rowID: Int?)] = []
    @ObservationIgnored var hasLoadedHistory = false
    /// `eventCount` when the stored transcript was last loaded; later events make the cached copy stale.
    @ObservationIgnored var eventsAtLoad = 0
    @ObservationIgnored var untitled: String
    /// Display ids that keep a row's identity when the reducer re-keys a live item to its persisted id.
    @ObservationIgnored var rowAliases: [String: String] = [:]
    @ObservationIgnored var identitySnapshot = RowIdentity()
    @ObservationIgnored var knownRowIDs: Set<String> = []
    @ObservationIgnored var tracksFreshness = false

    init(
        target: ChatTarget,
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        preferences: Preferences,
        makeRecorder: @escaping () -> any VoiceRecording,
        makeTranscriber: @escaping () -> any SpeechTranscribing,
        drafts: ChatDraftStore = ChatDraftStore(),
        history cachedHistory: [RawMessage]? = nil,
        fallbackModel: String? = nil,
        models: ModelCatalog? = nil,
        modelFilter: ModelFilterStore? = nil,
        modelSnapshots: ModelSnapshotStore? = nil,
        haptics: ComposerHaptics = .live,
        sleep: @escaping Sleep = Sleeper.real,
        coalescingInterval: Duration = .milliseconds(33),
        now: @escaping () -> Date = Date.init
    ) {
        self.target = target
        self.dashboard = dashboard
        self.gateway = gateway
        self.preferences = preferences
        self.drafts = drafts
        self.sleep = sleep
        self.coalescingInterval = coalescingInterval
        self.now = now
        composer = ComposerViewModel(makeRecorder: makeRecorder, makeTranscriber: makeTranscriber, haptics: haptics)
        images = MediaImageLoader(dashboard: dashboard)
        modelControls = ModelControls(
            catalog: models ?? ModelCatalog(dashboard: dashboard), filter: modelFilter ?? .ephemeral(),
            profile: target.profile, gateway: gateway, awaitsServerState: target.storedID != nil
        )

        let stored: String?
        switch target {
        case let .session(summary):
            untitled = "Untitled session"
            title = summary.title ?? untitled
            isPinned = summary.pinned
            model = summary.model
            stored = summary.id
        case .newChat:
            untitled = "New chat"
            title = untitled
            isPinned = false
            model = fallbackModel
            stored = nil
        case let .bot(bot):
            untitled = bot.title
            title = bot.title
            isPinned = false
            model = bot.model
            stored = bot.canonicalSession?.id
        }
        storedSessionID = stored
        if stored != nil, let cachedHistory {
            // Seen before: the stored transcript is shown in the first frame and refreshed once the chat attaches.
            transcript = ChatTranscript(history: cachedHistory)
            hasLoadedHistory = true
            phase = .ready
            tracksFreshness = false
            transcriptDidChange()
            tracksFreshness = true
        } else {
            // Only a chat with stored history has anything to load; an empty chat is ready at once.
            phase = stored == nil ? .ready : .loading
            tracksFreshness = stored == nil
        }
        modelControls.adopt(model: model, provider: nil, reasoningEffort: nil, fast: nil)
        modelControls.resolveRuntime = { [weak self] in try await self?.runtimeIDForModelChange() }
        // An existing chat opens showing what it showed last time (else its list row's model), not a default that flips.
        if let stored, let remembered = modelSnapshots?.snapshot(for: SessionKey(id: stored, profile: target.profile)) {
            modelControls.seed(remembered)
        }
        modelControls.onChange = { [weak self, weak modelSnapshots] remembered in
            guard let self, let stored = storedSessionID else { return }
            modelSnapshots?.save(remembered, for: SessionKey(id: stored, profile: target.profile))
        }
        composer.modelControls = modelControls
        if let key = target.draftKey, let draft = drafts.draft(for: key) { composer.draft = draft }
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

    /// The model's friendly name for the header ("claude-opus-4-6" → "Opus 4.6"); follows picks made on this screen.
    var modelSubtitle: String? {
        guard let model = modelControls.model, !model.isEmpty else { return nil }
        return ModelDisplayName.displayName(model)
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

    /// The expanded ids among the ones a row owns (its own id and, for tool groups, its tools'), so a row only
    /// re-renders when its own disclosure state changes.
    func expansion(of row: ChatRow) -> Set<String> {
        switch row {
        case let .tools(id, tools):
            expandedIDs.intersection([id] + tools.map(\.id))
        case let .reasoning(block):
            expandedIDs.contains(block.id) ? [block.id] : []
        default:
            []
        }
    }

    func toggleExpanded(_ id: String) {
        if !expandedIDs.insert(id).inserted { expandedIDs.remove(id) }
    }

    // MARK: Lifecycle

    /// Runs for as long as the chat screen is visible: subscribes to the gateway and keeps the transcript live.
    /// Cancel the surrounding task (SwiftUI `.task`) to stop; the draft is kept for the next time this chat opens.
    func run() async {
        Self.log.debug("run begins")
        defer { Self.log.debug("run ends") }
        let events = gateway.events()
        let requests = gateway.serverRequests()
        let states = gateway.connectionStates()
        needsAttach = true
        async let eventLoop: Void = consume(events)
        async let requestLoop: Void = consume(requests)
        async let stateLoop: Void = consume(states)
        _ = await (eventLoop, requestLoop, stateLoop)
        flush()
        saveDraft()
        if let stored = storedSessionID, eventCount > eventsAtLoad { onHistoryStale?(stored) }
    }

    /// The stored transcript ends with a finished assistant message (or is empty): no turn was mid-flight when it was read.
    nonisolated private static func isSettled(_ rows: [RawMessage]) -> Bool {
        guard let last = rows.last else { return true }
        return last.role == .assistant && last.toolCalls.isEmpty
    }

    /// Retries opening after a failure.
    func reload() async {
        await attach()
    }

    /// The only way for the extension files to change the transcript; callers follow with `transcriptDidChange()`
    /// (rows are rebuilt once per batch, not per mutation).
    func updateTranscript(_ body: (inout ChatTranscript) -> Void) {
        body(&transcript)
    }

    /// Saves the draft after a failed send restored its text, merging with what the store already holds: the screen may be
    /// gone and the chat reopened meanwhile, and neither draft may overwrite the other.
    func saveDraftKeepingStored() {
        guard let key = target.draftKey ?? storedSessionID.map(ChatTarget.draftKey(forStoredID:)) else { return }
        let mine = composer.draft
        guard let stored = drafts.draft(for: key), !stored.isEmpty, stored != mine, !mine.contains(stored) else {
            drafts.save(mine, for: key)
            return
        }
        drafts.save(mine.isEmpty ? stored : mine + "\n" + stored, for: key)
    }

    func saveDraft() {
        guard let key = target.draftKey ?? storedSessionID.map(ChatTarget.draftKey(forStoredID:)) else { return }
        drafts.save(composer.draft, for: key)
    }

    private func consume(_ events: AsyncStream<GatewayEvent>) async {
        for await event in events { receive(event) }
    }

    private func consume(_ requests: AsyncStream<ServerRequest>) async {
        for await request in requests { receive(request) }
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
                if !hasLoadedHistory, storedSessionID != nil { phase = .failed(reason) }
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
        defer {
            endHolding()
            sentDuringAttach = []
        }
        if !hasLoadedHistory { phase = .loading }
        do {
            // The REST history does not depend on the socket round trip, so both run at once (one latency, not two).
            async let fetched = dashboard.messages(sessionID: stored, profile: target.profile)
            let live = try await resume(stored)
            var rows = try await fetched
            // A turn in flight when the history was read: events between that read and the resume would be missing,
            // so read it again now that the socket delivers them.
            if live.running || !Self.isSettled(rows) {
                rows = try await dashboard.messages(sessionID: live.storedID, profile: target.profile)
            }
            onHistoryLoaded?(live.storedID, rows)
            eventsAtLoad = eventCount
            // `replaceHistory` keeps local messages that are still unsent and the pending request cards.
            transcript.replaceHistory(rows)
            let sentMeanwhile = reinstateMessagesSentDuringAttach()
            transcript.setRunning(live.running || sentMeanwhile, at: now())
            phase = .ready
            transcriptDidChange()
            hasLoadedHistory = true
            pinWindowIfNeeded()
            tracksFreshness = true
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

    /// A message submitted while the history was in flight may be missing from it (the fetch can predate the server's
    /// write) and `replaceHistory` drops sent messages as "already in the history": put the missing ones back.
    /// A message is in the history when its server row id (`row-N`) is there; without a row id the text decides.
    /// Returns whether any message was submitted meanwhile (its turn is then running even if the resume said idle).
    private func reinstateMessagesSentDuringAttach() -> Bool {
        let sent = sentDuringAttach
        sentDuringAttach = []
        let ids = Set(transcript.items.map(\.id))
        var historyTexts = transcript.items.compactMap { item -> String? in
            if case let .user(message) = item, !message.id.hasPrefix("local-") { return message.text }
            return nil
        }
        for (message, rowID) in sent {
            if let rowID {
                if ids.contains("row-\(rowID)") { continue }
            } else if let index = historyTexts.firstIndex(of: message.text) {
                historyTexts.remove(at: index)
                continue
            }
            transcript.appendLocalUserMessage(
                id: message.id, text: message.text, attachments: message.attachments, at: message.timestamp ?? now()
            )
            transcript.updateDelivery(of: message.id, to: .sent)
        }
        return !sent.isEmpty
    }

    /// `session.resume` for the stored session; concurrent callers share one request. The runtime id is adopted (and
    /// the server's open requests applied) inside the shared task, so every caller sees them once it returns.
    func resume(_ stored: String) async throws -> LiveSession {
        if let resumeTask { return try await resumeTask.value }
        let profile = target.profile
        let task = Task { () throws -> LiveSession in
            let live = try await self.gateway.resumeSession(storedID: stored, profile: profile)
            self.adopt(live)
            self.syncOpenRequests(live)
            return live
        }
        resumeTask = task
        defer { resumeTask = nil }
        return try await task.value
    }

    func adopt(_ live: LiveSession) {
        runtime = live
        storedSessionID = live.storedID
        if let liveModel = live.model, !liveModel.isEmpty { model = liveModel }
        modelControls.adopt(live)
    }

    /// The server's open approval/clarify requests are the truth after a resume: drop cards it no longer waits for.
    /// Runs right after the runtime id is adopted, before any further await, so requests that arrive later (they are
    /// held until the attach finishes) are never mistaken for stale ones.
    private func syncOpenRequests(_ live: LiveSession) {
        let open = live.openRequests
        for pending in transcript.pendingRequests where !open.contains(where: { $0.id == pending.id }) {
            transcript.resolveRequest(id: pending.id)
        }
        for request in open { transcript.receive(request) }
        transcriptDidChange()
        onOpenRequests?(live.runtimeID, live.storedID, open)
    }

    // MARK: Rows

    func transcriptDidChange() {
        updateRowIdentity()
        let built = ChatRow.build(
            items: transcript.items, answered: answered, requests: transcript.pendingRequests, aliases: rowAliases
        )
        for row in built where knownRowIDs.insert(row.id).inserted && tracksFreshness {
            freshRowIDs.insert(row.id)
        }
        allRows = built
        pinWindowIfNeeded()
        composer.isTurnRunning = transcript.isRunning
        composer.hasConversation = transcript.items.contains { if case .user = $0 { true } else { false } }
    }

    /// Fixes the window's first row the first time rows exist after the history is in (so it never pins to a partial load).
    func pinWindowIfNeeded() {
        guard windowAnchorID == nil, hasLoadedHistory, !allRows.isEmpty else { return }
        windowAnchorID = allRows[TranscriptWindow.pageStart(before: allRows.count, in: allRows)].id
    }

    // MARK: Transcript window

    /// Index of the first rendered row among `rows` (the preference-filtered rows).
    func windowStart(in rows: [ChatRow]) -> Int {
        TranscriptWindow.start(in: rows, anchorID: windowAnchorID)
    }

    /// Reveals the next page of older rows.
    func showEarlier() {
        let rows = self.rows
        let current = windowStart(in: rows)
        let next = TranscriptWindow.revealedStart(in: rows, from: current)
        guard next < current else { return }
        windowAnchorID = rows[next].id
    }

    /// The reducer re-keys a finished turn's live reasoning/assistant items to their persisted ids; the row keeps the
    /// id it was first shown with so SwiftUI keeps the view (no teardown, no lost expansion state).
    private func updateRowIdentity() {
        let current = RowIdentity(items: transcript.items)
        rowAliases.merge(RowIdentity.aliasUpdates(old: identitySnapshot.reasoning, new: current.reasoning, existing: rowAliases)) { $1 }
        rowAliases.merge(RowIdentity.aliasUpdates(old: identitySnapshot.assistant, new: current.assistant, existing: rowAliases)) { $1 }
        identitySnapshot = current
    }
}

/// The ids of the transcript items whose identity the reducer may change (reasoning blocks and assistant bubbles).
nonisolated struct RowIdentity: Equatable {
    var reasoning: [String] = []
    var assistant: [String] = []

    init() {}

    init(items: [TranscriptItem]) {
        for item in items {
            switch item {
            case let .reasoning(block): reasoning.append(block.id)
            case let .assistant(message): assistant.append(message.id)
            default: break
            }
        }
    }

    /// `new id → first-seen id` for items that were re-keyed in place: same position, a live id that vanished.
    static func aliasUpdates(old: [String], new: [String], existing: [String: String]) -> [String: String] {
        guard old.count == new.count else { return [:] }
        let current = Set(new)
        var updates: [String: String] = [:]
        for (oldID, newID) in zip(old, new) where oldID != newID && !current.contains(oldID) {
            guard oldID.hasPrefix("live-") || existing[oldID] != nil else { continue }
            updates[newID] = existing[oldID] ?? oldID
        }
        return updates
    }
}
