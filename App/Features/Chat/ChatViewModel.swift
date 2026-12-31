import Foundation
import HermesChat
import HermesCore
import Observation

/// A user message on its way to the server (kept so a failed send can be retried without losing anything).
nonisolated struct OutgoingMessage: Equatable {
    /// How the server is asked to take it.
    enum Route: Equatable {
        /// An ordinary `prompt.submit`.
        case submit
        /// Into the running turn after its next tool call.
        case steer
        /// Drops a user turn and everything after it first (regenerate, edit).
        case rewind(RewindPlan)
    }

    var localID: String
    var text: String
    /// What the row shows when it differs from what is sent (a skill's expanded body is sent, its invocation is shown).
    var displayText: String?
    var attachments: [PendingAttachment]
    var route: Route = .submit
    /// An attempt to submit it ended without an answer (the socket died, the answer never came): the server may have it. It is
    /// asked about the stored tail before it is sent again (`ChatViewModel.storedCopy`).
    var maybeSent = false
    /// Typed, or spoken in a voice conversation (adds the voice parameters to `prompt.submit`).
    var origin: PromptOrigin = .typed
    /// Pictures already in the host's upload folder (by attachment id, or the old path of a rewound one): a retry names them
    /// again instead of sending their bytes again.
    var uploaded: [String: HostImage] = [:]
    /// The message's identity on the wire (`prompt.submit` `submission_id`), minted once: every attempt to send this message
    /// (retry, resend after a reconnect, the delivery whose answer was lost) carries it, so a server with session authority
    /// admits the message once however many times it is asked.
    let submissionID = SubmissionID.make()

    init(
        localID: String,
        text: String,
        displayText: String? = nil,
        attachments: [PendingAttachment],
        route: Route = .submit,
        origin: PromptOrigin = .typed
    ) {
        self.localID = localID
        self.text = text
        self.displayText = displayText
        self.attachments = attachments
        self.route = route
        self.origin = origin
    }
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

    // MARK: Observable state

    let target: ChatTarget
    let composer: ComposerViewModel
    let images: MediaImageLoader
    /// Model, reasoning level and speed of this chat (the composer's pills and picker).
    let modelControls: ModelControls
    /// Voice mode of this chat: its state for the composer and the voice bar, and the chat side of a conversation.
    let voice: VoiceChatController
    /// Context usage, busy-turn policy, the local queue, an edit in progress, command output and confirmations.
    let controls = ChatControlState()
    /// The project and branch the header chip shows, and whether a move is under way.
    let workspace: ChatWorkspaceState

    private(set) var phase: Phase
    private(set) var transcript = ChatTranscript()
    var title: String
    var isPinned: Bool
    private(set) var connection: GatewayConnectionState = .connecting
    private(set) var storedSessionID: String?
    /// The chat this one was branched from (`nil` for an ordinary chat): from the list row that opened it, or from the
    /// branch made here. A chat opened without that knowledge asks the chat list (`forkParent`).
    private(set) var forkParentID: String?
    /// The rows, which of them fade in, the rendered window and the disclosure state (see `RowPresentation`).
    private(set) var presentation = RowPresentation()
    var answeringRequestIDs: Set<String> = []
    /// Bumped on every message that reaches the transcript (the view jumps to the bottom and follows, see `sendKind`).
    var sendCount = 0
    /// How the message behind the last `sendCount` bump is treated by the transcript's scroll (`ChatFollowRule.SendKind`).
    var sendKind = ChatFollowRule.SendKind.message
    /// The transcript holds a user message the server has (Undo needs one). Mirrored in `transcriptDidChange` so the
    /// "…" menu does not read the whole transcript, which changes with every streamed batch.
    private(set) var hasSentUserMessage = false
    /// The row of the newest approval or clarify card, `nil` while none waits (the transcript scrolls a new one into view).
    private(set) var newestRequestRowID: String?
    /// How many finished side answers (`/btw`, `/background`) the transcript holds: the view badges the jump button when one
    /// arrives below the visible part.
    private(set) var sideCardCount = 0
    /// How many turns began in this chat, whoever sent the message (`ChatTranscript.turnCount`): the transcript arms its stop at
    /// the reply's top for each. Mirrored in `transcriptDidChange` so the view does not read the whole transcript.
    private(set) var turnCount = 0
    /// One-shot error text for a toast (set by failed actions).
    var errorMessage: String?
    /// What the status line says while a picture goes out ("Uploading picture… 40%").
    var uploadNote: String?
    /// The server answered that it has no HTTP image route: pictures go over the socket.
    @ObservationIgnored var lacksImageRoute = false
    /// The screen is gone (`run()` ended): a delivery that fails now has no row anyone sees.
    @ObservationIgnored var isClosed = false
    /// What this model last put in the draft store: anything else there was typed on a screen of this chat opened since.
    @ObservationIgnored private var savedDraft: String?
    /// A row the artifacts sheet asked to bring into view (the transcript scrolls to it and clears it).
    var jumpRequest: TranscriptJump?
    /// Where the reader left this chat, for the transcript's first layout to open on instead of the end: set while the screen
    /// opens (`adoptOpeningPosition`), taken by the transcript once it is used.
    var openPosition: TranscriptPosition?
    /// New content arrived below the place the chat was reopened at, while the reader was away: the jump button carries a dot.
    private(set) var unreadBelow = false

    // MARK: Dependencies and internal state (shared with the extensions)

    @ObservationIgnored let dashboard: any DashboardServicing
    @ObservationIgnored let gateway: any GatewayServicing
    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored let context: ChatSessionContext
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
    /// Local ids of the messages sent while the socket was down and not submitted yet, oldest first (`ChatViewModel+Outbox`).
    @ObservationIgnored var outbox: [String] = []
    @ObservationIgnored var answered: [AnsweredRequest] = []
    /// Events of this chat's session that can change its transcript (`GatewayEvent.Kind.changesTranscript`); the info,
    /// title, status and ready signals a reconnect brings do not count, or a cached chat would be dropped by every one.
    @ObservationIgnored var eventCount = 0
    /// Bumped by every `transcriptDidChange`: the artifacts stamp's proof that the transcript changed, also when a refreshed
    /// history has the same length and last item (`replaceHistory`).
    @ObservationIgnored var transcriptRevision = 0
    @ObservationIgnored var needsAttach = true
    /// The pending retries of an attach that failed on a socket that stayed up (`retryAttach`).
    @ObservationIgnored var attachRetry: Task<Void, Never>?
    /// Events and requests that wait for a resume/create/history load in flight (see `AttachBuffer`).
    @ObservationIgnored var attachBuffer = AttachBuffer()
    /// What other clients added to this chat, read from the stored rows (see `ChatViewModel+OtherClients`).
    @ObservationIgnored var otherClients = OtherClientSync()
    /// The look at the server's open requests a turn that moves on past an open card asks for (see `requestsMayBeAnswered`).
    @ObservationIgnored var requestLook = RequestLook()
    /// The chat list's title for this chat, as last seen: a rename made elsewhere reaches the header through it.
    @ObservationIgnored var listTitle = ListTitleFollow()
    /// Steers waiting for the running turn to take them, read from the stored rows (see `ChatViewModel+Steering`).
    @ObservationIgnored var steerSettle = SteerSettle()
    @ObservationIgnored var hasLoadedHistory = false
    /// `eventCount` when the stored transcript was last loaded; later events make the cached copy stale.
    @ObservationIgnored var eventsAtLoad = 0
    /// The position the chat opened at, until the first server copy has been compared with it (`noteNewContentBelow`).
    @ObservationIgnored var restoredPosition: TranscriptPosition?
    /// When the chat counts as read (see `ChatViewModel+ReadMark`).
    @ObservationIgnored var readMark = ReadMark()
    @ObservationIgnored let untitled: String
    /// The artifacts derived at the last opening of the sheet and what the host said of their files (see `ArtifactsIndex`).
    @ObservationIgnored let artifactsIndex = ArtifactsIndex()

    // swiftlint:disable:next function_body_length - the first frame is composed here, from the cache and the saved place
    init(
        target: ChatTarget,
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        preferences: Preferences,
        context: ChatSessionContext,
        makeRecorder: @escaping () -> any VoiceRecording,
        makeTranscriber: @escaping () -> any SpeechTranscribing,
        fallbackModel: String? = nil,
        fallbackProvider: String? = nil,
        workspace: ChatWorkspaceState = ChatWorkspaceState(),
        haptics: ComposerHaptics = .live,
        sleep: @escaping Sleep = Sleeper.real,
        coalescingInterval: Duration = .milliseconds(33),
        now: @escaping () -> Date = Date.init
    ) {
        self.target = target
        self.workspace = workspace
        self.dashboard = dashboard
        self.gateway = gateway
        self.preferences = preferences
        self.context = context
        self.sleep = sleep
        self.coalescingInterval = coalescingInterval
        self.now = now
        composer = ComposerViewModel(makeRecorder: makeRecorder, makeTranscriber: makeTranscriber, haptics: haptics)
        composer.attachFailed = context.attachFailed
        let voice = VoiceChatController(coordinator: context.voice)
        self.voice = voice
        images = MediaImageLoader(dashboard: dashboard, profile: target.profile)
        modelControls = ModelControls(
            catalog: context.catalog, filter: context.modelFilter,
            profile: target.profile, gateway: gateway, awaitsServerState: target.storedID != nil
        )

        let stored: String?
        let model: String?
        let provider: String?
        switch target {
        case let .session(summary):
            untitled = SessionSummary.untitledTitle
            title = summary.title ?? untitled
            isPinned = summary.pinned
            model = summary.model
            provider = nil  // a stored row names no provider: the snapshot or the resumed session tells
            stored = summary.id
            forkParentID = summary.forkParentID
        case .newChat:
            untitled = "New chat"
            title = untitled
            isPinned = false
            model = fallbackModel
            provider = fallbackProvider
            stored = nil
        case let .bot(bot):
            untitled = bot.title
            title = bot.title
            isPinned = false
            model = bot.model
            provider = bot.provider
            stored = bot.canonicalSession?.openID
        }
        storedSessionID = stored
        if let stored, let cached = context.transcripts.history(for: SessionKey(id: stored, profile: target.profile)) {
            // Seen before: the stored transcript is shown in the first frame and refreshed once the chat attaches.
            // Neither it nor the first server copy fades in: whatever the refresh changes just appears.
            transcript = ChatTranscript(history: cached.projection)
            hasLoadedHistory = true
            phase = .ready
            transcriptDidChange()
            adoptOpeningPosition()
        } else {
            // Only a chat with stored history has anything to load; an empty chat is ready at once.
            phase = stored == nil ? .ready : .loading
            presentation.animatesNewRows = stored == nil
        }
        modelControls.adopt(model: model, provider: provider, reasoningEffort: nil, fast: nil)
        modelControls.resolveRuntime = { [weak self] in try await self?.runtimeIDForModelChange() }
        // An existing chat opens showing what it showed last time (else its list row's model), not a default that flips.
        if let stored, let remembered = context.modelSnapshots.snapshot(for: SessionKey(id: stored, profile: target.profile)) {
            modelControls.seed(remembered)
        }
        modelControls.onChange = { [weak self] remembered in
            guard let self, let stored = storedSessionID else { return }
            context.modelSnapshots.save(remembered, for: SessionKey(id: stored, profile: target.profile))
        }
        composer.modelControls = modelControls
        composer.suggestions = ComposerSuggestionsModel(
            service: gateway,
            scope: { [weak self] in
                .init(runtimeID: self?.runtime?.runtimeID, profile: self?.target.profile, cwd: self?.workspaceFolder)
            },
            agents: { [context] in context.roster() }
        )
        if let key = draftKey, let draft = context.drafts.draft(for: key) { composer.draft = draft }
        composer.voice = voice
        voice.attach(self)
    }

    // MARK: Derived state

    var isRunning: Bool { transcript.isRunning }

    private var display: RowPresentation.Display {
        .init(showReasoning: preferences.showReasoning, showTools: preferences.showToolActivity)
    }

    /// The rows to render: the window's tail under the "Show Reasoning" / "Show Tool Calls" preferences
    /// (failed tools always show).
    var rows: [ChatRow] { presentation.rows(display) }

    /// What the transcript shows: `rows`, with every reply cut into Markdown blocks (see `TranscriptEntry`).
    var entries: [TranscriptEntry] { presentation.entries(display) }

    /// Older rows are held back (see `TranscriptWindow`); scrolling up pages them in.
    var hasEarlierRows: Bool { presentation.hasEarlier(display) }

    /// The status line (shimmering "Thinking" + timer) shows while a turn runs and nothing else shows progress. A message
    /// that goes out (send, regenerate, edit, a queued message leaving the queue) shows it from the same update as the
    /// message itself: the end of the chat then only ever moves up when the server's first event arrives a moment later,
    /// and that event's status takes this row over in place (same row id, same height).
    var showsStatusLine: Bool {
        guard transcript.pendingRequests.isEmpty else { return false }
        guard transcript.isRunning else { return awaitsStartedTurn }
        // A provider that stands still is what the reader has to see, also under a reply that is half written (the line
        // below says why nothing arrives; without it the half-written reply and "working" look like progress).
        if transcript.providerWait != nil { return true }
        switch transcript.items.last {
        case let .reasoning(block)? where block.isStreaming && preferences.showReasoning: return false
        case let .tool(tool)? where tool.status == .running && preferences.showToolActivity: return false
        case let .assistant(message)? where message.isStreaming && !message.text.isEmpty: return false
        default: return true
        }
    }

    /// When the status line's timer starts: the turn's start, or the message's own time while the turn is not announced
    /// yet (the timer then does not appear a moment later).
    var statusStartedAt: Date? {
        if let started = transcript.turnStartedAt { return started }
        guard awaitsStartedTurn, case let .user(message)? = transcript.items.last else { return nil }
        return message.timestamp
    }

    /// The words of the status line: see `StatusLabel`.
    var statusLabel: String {
        if let uploadNote { return uploadNote }
        // The gateway's note that the provider stands still wins over whatever the status line said before it.
        if let wait = transcript.providerWait {
            return StatusLabel.text(wait, kind: .wait, showsToolActivity: preferences.showToolActivity)
        }
        var toolRunning = false
        if case let .tool(tool)? = transcript.items.last, tool.status == .running { toolRunning = true }
        return StatusLabel.text(
            transcript.statusText, kind: transcript.statusKind, showsToolActivity: preferences.showToolActivity, toolRunning: toolRunning
        )
    }

    /// The working indicator the user picked (Settings → Chat).
    var workingIndicator: WorkingIndicatorStyle { preferences.workingIndicator }

    /// The model's friendly name for the header ("claude-opus-4-6" → "Opus 4.6", "Sonnet 4.6 · OpenRouter" while another
    /// provider offers the same name); follows picks made on this screen.
    var modelSubtitle: String? { modelControls.title }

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

    func toggleExpanded(_ id: String) {
        presentation.toggleExpanded(id)
        // A turn's action row appears with its toggle: the rows are rebuilt.
        if id.hasPrefix("turn-") { transcriptDidChange() }
    }

    /// The key of this chat's draft (a new chat has none until its session exists).
    private var draftKey: String? {
        target.draftKey ?? storedSessionID.map { ChatTarget.draftKey(forStoredID: $0, profile: target.profile) }
    }

    var cacheKey: SessionKey? {
        storedSessionID.map { SessionKey(id: $0, profile: target.profile) }
    }

    // MARK: Lifecycle

    /// Runs for as long as the chat screen is visible: subscribes to the gateway and keeps the transcript live.
    /// Cancel the surrounding task (SwiftUI `.task`) to stop; the draft is kept for the next time this chat opens.
    func run() async {
        isClosed = false
        let events = gateway.events()
        let requests = gateway.serverRequests()
        let states = gateway.connectionStates()
        needsAttach = true
        if voice.startsWhenReady {
            voice.startsWhenReady = false
            voice.start()
        }
        startFollowingListTitle()
        async let eventLoop: Void = consume(events)
        async let requestLoop: Void = consume(requests)
        async let stateLoop: Void = consume(states)
        _ = await (eventLoop, requestLoop, stateLoop)
        stopFollowingListTitle()
        requestLook.task?.cancel()
        otherClients.probe?.cancel()
        otherClients.task?.cancel()
        steerSettle.task?.cancel()
        steerSettle.soon?.cancel()
        attachRetry?.cancel()
        flush()
        await voice.endAndWait()
        isClosed = true
        restoreUndeliveredToDraft()
        restoreOutboxToDraft()
        restoreQueueToDraft()
        saveDraft()
        // Live events changed the chat: the cached copy is out of date. It is dropped and fetched again at once (a Bot Chat is
        // never in the chat list, so no list refresh would ever bring it back), and the next open shows the fresh one.
        if let key = cacheKey, eventCount > eventsAtLoad {
            context.transcripts.remove(key)
            context.refetchTranscript(key)
        }
    }

    /// The stored transcript ends with a finished assistant message (or is empty): no turn was mid-flight when it was read.
    nonisolated private static func isSettled(_ rows: [RawMessage]) -> Bool {
        guard let last = rows.last else { return true }
        return last.role == .assistant && last.toolCalls.isEmpty
    }

    /// The only way for the extension files to change the transcript; callers follow with `transcriptDidChange()`
    /// (rows are rebuilt once per batch, not per mutation).
    func updateTranscript(_ body: (inout ChatTranscript) -> Void) {
        body(&transcript)
    }

    /// Saves the draft after a failed send restored its text, merging with what the store already holds: the screen may be
    /// gone and the chat reopened meanwhile, and neither draft may overwrite the other.
    func saveDraftKeepingStored() {
        guard let key = draftKey else { return }
        let mine = draftToKeep
        guard let stored = context.drafts.draft(for: key), !stored.isEmpty, stored != mine, stored != savedDraft,
              !mine.contains(stored) else { return saveDraft() }
        context.drafts.save(mine.isEmpty ? stored : mine + "\n" + stored, for: key)
    }

    func saveDraft() {
        guard let key = draftKey else { return }
        savedDraft = draftToKeep
        context.drafts.save(draftToKeep, for: key)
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
                if needsAttach {
                    needsAttach = false
                    if !(await attach()) { retryAttach() }
                }
                // What was sent while the socket was down goes out now, after the history it must not duplicate was read.
                flushOutbox()
            case .reconnecting, .disconnected, .connecting:
                // `.connecting` is a drop too: a socket that `reconnectNow()` found silent is closed and opened again at once, so
                // it goes `connected`, `connecting`, `connected` without a `reconnecting` in between (and a connect that is
                // only starting has no runtime and attaches anyway). Skipping the attach there left a turn that ended or died
                // with the server on screen as "Working" for good.
                needsAttach = true
                attachRetry?.cancel()
                // The runtime id belongs to the dead socket: a send before the re-attach finishes must share its resume.
                runtime = nil
            case let .failed(reason):
                needsAttach = true
                attachRetry?.cancel()
                // The full-screen error already says it while nothing is shown; otherwise it is a toast.
                if !hasLoadedHistory, storedSessionID != nil { phase = .failed(reason) } else { errorMessage = reason }
            }
        }
    }

    /// Resumes the session on the (re)connected socket and loads the stored transcript. False when that failed (`needsAttach`
    /// is then set again); a failure shows as a toast, or as the full-screen error while nothing is shown yet, unless
    /// `announcingFailure` is off (a retry of a failure already announced).
    @discardableResult
    func attach(announcingFailure: Bool = true) async -> Bool {
        guard let stored = storedSessionID else {
            // New chat / bot without a Bot Chat yet: the session is created on the first send.
            phase = .ready
            return true
        }
        beginHolding()
        defer {
            endHolding()
            attachBuffer.sent = []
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
            let key = SessionKey(id: live.storedID, profile: target.profile)
            // Parsing the rows (a long chat has thousands) happens off the main actor; a copy equal to the cached one
            // reuses the cached projection. Events arriving meanwhile are held, as during the fetch.
            let projection = await HistoryProjector.project(rows, reusing: context.transcripts.history(for: key))
            try Task.checkCancellation()
            context.transcripts.store(rows, projection: projection, for: key)
            eventsAtLoad = eventCount
            // `replaceHistory` keeps local messages that are still unsent and the pending request cards.
            transcript.replaceHistory(projection)
            let sentMeanwhile = reinstateMessagesSentDuringAttach(historyIsSettled: Self.isSettled(rows))
            // The turn counts from the gateway's own start (`turn_started_at`), so a chat reopened mid-turn continues the timer.
            transcript.setRunning(live.running || sentMeanwhile, at: now(), serverStart: live.turnStartedAt)
            // A steer the stored rows do not hold, in a turn that is over, was dropped (a stop clears it): it can be sent again.
            if !transcript.isRunning { transcript.finalizeSteers(interrupted: true) }
            noteServerCopyShown()
            phase = .ready
            let firstLoad = !hasLoadedHistory
            hasLoadedHistory = true
            transcriptDidChange()
            if firstLoad { adoptOpeningPosition() }
            noteNewContentBelow()
            // The transcript is complete: rows that appear from here on fade in.
            presentation.animatesNewRows = true
            needsAttach = false
            return true
        } catch is CancellationError {
            return true
        } catch {
            needsAttach = true
            if hasLoadedHistory {
                phase = .ready
                if announcingFailure { errorMessage = ErrorText.describe(error) }
            } else {
                phase = .failed(ErrorText.describe(error))
            }
            return false
        }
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
        if case .bot = target {
            context.awaitingInput.learn(storedID: live.storedID, profile: target.profile, isBotChat: true)
        } else {
            context.awaitingInput.learn(storedID: live.storedID, profile: target.profile)
        }
        modelControls.adopt(live)
        Task { await loadControls(runtimeID: live.runtimeID) }
    }

    /// The server's open approval/clarify requests are the truth after a resume: drop cards it no longer waits for.
    /// Runs right after the runtime id is adopted, before any further await, so requests that arrive later (they are
    /// held until the attach finishes) are never mistaken for stale ones.
    private func syncOpenRequests(_ live: LiveSession) {
        updateTranscript { $0.replacePendingRequests(live.openRequests) }
        transcriptDidChange()
        context.awaitingInput.replace(
            runtimeID: live.runtimeID, storedID: live.storedID, with: live.openRequests, turnStartedAt: live.turnStartedAt
        )
    }

    // MARK: Rows

    func transcriptDidChange() {
        transcriptRevision &+= 1
        // A side task that still runs shows in the strip above the composer (always on screen, with its prompt); its card
        // appears in the transcript with the answer, so one task is never drawn twice.
        let finishedSide = controls.side.tasks.filter { !$0.isRunning }
        presentation.update(
            items: transcript.items, answered: answered, sideTasks: finishedSide, agentGroups: controls.agents.groups,
            requests: transcript.pendingRequests, display: display, pinsWindow: hasLoadedHistory, isRunning: transcript.isRunning,
            cwd: workspaceFolder, replyStartItemID: transcript.replyStartID
        )
        if finishedSide.count != sideCardCount { sideCardCount = finishedSide.count }
        composer.isTurnRunning = transcript.isRunning
        // The header's "working m:ss" counts from the transcript's own turn start, the one the status line counts from.
        if composer.turnStartedAt != transcript.turnStartedAt { composer.turnStartedAt = transcript.turnStartedAt }
        let awaitingRequest = !transcript.pendingRequests.isEmpty
        if awaitingRequest != composer.isAwaitingRequest { composer.isAwaitingRequest = awaitingRequest }
        let awaitingClarify = singleClarifyQuestion != nil
        if awaitingClarify != composer.isAwaitingClarify { composer.isAwaitingClarify = awaitingClarify }
        if !composer.hasConversation {
            composer.hasConversation = transcript.items.contains { if case .user = $0 { true } else { false } }
        }
        hasSentUserMessage = lastSentUserMessage != nil
        if transcript.turnCount != turnCount { turnCount = transcript.turnCount }
        let newestRequest = transcript.pendingRequests.last.map { "request-\($0.id)" }
        if newestRequest != newestRequestRowID { newestRequestRowID = newestRequest }
        noteReadContentChange()
        drainQueueIfIdle()
    }

    /// Reveals the next page of older rows.
    func showEarlier() {
        presentation.showEarlier(display)
    }

    /// Moves the rendered window straight to the page that holds the transcript item `itemID` (see `RowPresentation.reveal`).
    func revealRow(holding itemID: String) {
        presentation.reveal(itemID: itemID, display)
    }

    // MARK: Reading position

    /// Whether an entry is the same row after a reload (`row-12`, `row-12#2`, a tool group named by its first call): only those
    /// can be a reading position. The status line, request cards, a message still on its way and rows made by a live stream
    /// under a temporary id are not there the next time.
    nonisolated static func isStablePositionID(_ id: String) -> Bool {
        id.hasPrefix("row-") || id.hasPrefix("tools-tool-")
    }

    /// Remembers where the reader is (the transcript tells when a scroll comes to rest, on leaving and on backgrounding). A
    /// chat without a stored session has nothing to come back to.
    func savePosition(_ position: TranscriptPosition) {
        guard let key = cacheKey else { return }
        context.positions.save(position, for: TranscriptPositionStore.key(key))
    }

    /// The chat opens where the reader left it in the middle (Messages and Telegram do the same): the transcript's first layout
    /// puts the saved row back at its place on screen, nothing follows the end and the jump button offers it. The rendered
    /// window is moved back to hold that row first (older rows are otherwise only paged in on scrolling), so the rows
    /// the reader left are there in the first frame. Nothing is restored for a chat left at its end, and a share, a deep link
    /// or a Live Activity forgot the position before the chat was made (`AppSession.chatTarget`).
    func adoptOpeningPosition() {
        guard let key = cacheKey, let position = context.positions.position(for: TranscriptPositionStore.key(key)),
              !position.isAtEnd
        else { return }
        restoredPosition = position
        openPosition = position
        if let id = presentation.firstRevealableEntry(of: position.anchors.map(\.id), display) { presentation.reveal(entryID: id, display) }
    }

    /// The server's copy of a chat that was opened from the cache has landed: whatever is newer than the last row the reader
    /// saw sits below the restored place, and the jump button says so. Looked at once.
    func noteNewContentBelow() {
        guard let position = restoredPosition else { return }
        restoredPosition = nil
        guard let seenLast = position.lastID else { return }
        let newest = presentation.entries(display).last { Self.isStablePositionID($0.id) }?.id
        unreadBelow = newest != seenLast
    }
}

extension ChatViewModel {
    /// The transcript is complete or the user acted on it: rows that appear from now on fade in.
    func animateNewRows() {
        presentation.animatesNewRows = true
    }
}

extension ChatViewModel {
    /// A message the transcript will show under the persisted id `newID` keeps the row (and view) of `oldID`.
    func keepRowIdentity(_ newID: String, of oldID: String) {
        presentation.alias(newID, to: oldID)
    }
}
