import Foundation
import HermesCore

/// The transcript reducer owned by the chat view model. Pure value type: history rows and live gateway events go in,
/// a flat ordered `[TranscriptItem]` plus turn state comes out. The caller pre-filters events by runtime session id.
///
/// Sequencing: events carrying a `seq` no greater than the last applied one are ignored. `replaceHistory` resets the
/// watermark, so call it after a (re)subscription (a restarted backend restarts its sequence numbers). Re-sent
/// `message.delta` text is dropped by `(turn, segment, offset)`.
///
/// Settling: once a turn completed (or was stopped), content events (`reasoning.*`, `tool.*`, `message.delta`,
/// `message.interim`) are ignored until the next `message.start` or `setRunning(true)`, so redelivered frames cannot
/// start a phantom turn. A resumed mid-turn session therefore needs `setRunning(true, at:)` from the resume result.
public struct ChatTranscript: Sendable, Equatable {
    public private(set) var items: [TranscriptItem] = []
    public private(set) var isRunning = false
    /// Thinking/status line ("ruminating…", "Running terminal…"); `nil` when none. Never transcript content.
    public private(set) var statusText: String?
    /// What `statusText` is (a client shows its own indicator for `.spinner` and leaves `.tool` out when it hides tool activity).
    public private(set) var statusKind: StatusKind = .server
    /// The gateway's note that the running turn stands still on the provider (a retry countdown, a rate limit, a model that is
    /// loading), kept until the turn shows progress or ends. `nil` while the provider answers. The status line shows it even while
    /// a reply is half written, which is exactly when a vanished provider leaves the turn looking busy.
    public internal(set) var providerWait: String?
    /// When the running turn began, the one clock every timer of the turn counts from (the status line, the chat header, the
    /// Live Activity). Best source first: the gateway's own `turn_started_at`, else the time of the user message that began
    /// the turn, else the moment this device first saw the turn run (`turnStartSource`). Never persisted with the items, so a
    /// transcript opened from the cache never brings a stale start along: the resume that follows sets it.
    public private(set) var turnStartedAt: Date?
    /// Where `turnStartedAt` came from; `nil` while no turn runs. A better source replaces a weaker one, never the reverse.
    public private(set) var turnStartSource: TurnStartSource?
    public private(set) var pendingRequests: [ServerRequest] = []
    /// The first assistant bubble the newest turn produced, wherever the message that started it came from (this device's own
    /// send, a steered message, or another client's: the gateway fans a turn out to every client attached to the session, and
    /// no event carries the message that started it). `nil` until the turn's reply has text, and after a history replaced the
    /// items. A client lands this bubble at the top of the screen while the reply streams; it follows a re-keying of the bubble.
    public private(set) var replyStartID: String?
    /// How many turns began here (`message.start`, or the first content of a turn the transcript did not see start): a client
    /// that shows the end of the transcript arms its stop at the reply's top for each, whoever sent the message.
    public var turnCount: Int { turnCounter }

    private var lastSeq: Int?
    private var turn: Turn?
    private var turnCounter = 0
    private var noticeCounter = 0
    /// No active turn: late/duplicate content frames are ignored.
    private var settled = false
    private var lastCompletedTurnID: String?
    private var lastCompletedRowID: Int?
    /// A message or a turn began and no assistant bubble came after it yet: the next one is the reply start.
    private var awaitsReplyStart = false

    /// Bookkeeping for the assistant turn currently being streamed.
    private struct Turn: Equatable {
        var number: Int
        var turnID: String?
        /// Index in `items` where this turn's output starts.
        var startIndex: Int
        var segment: Int?
        /// The server sealed a segment (interim or a new `segment` number) during this turn.
        var serverSealed = false
        var itemCounter = 0
        var interimIDs: Set<String> = []
        /// UTF-16 units already applied per `message.delta` segment (key `-1` = unnumbered).
        var applied: [Int: Int] = [:]
    }

    /// Cheap stand-in swapped into `items` while a streaming item is mutated in place (avoids copying its string).
    private static let placeholder = TranscriptItem.notice(TranscriptNotice(id: "", kind: .info, message: ""))

    public init() {}

    public init(history: [RawMessage]) {
        replaceHistory(history)
    }

    public init(history: ProjectedHistory) {
        replaceHistory(history)
    }

    // MARK: - History

    /// Replaces everything with the projection of `rows`; local user messages that are still `.sending`, `.queued`
    /// or `.failed` stay at the end unless the fetched rows already contain them (same text, not older than the local
    /// message minus a clock-skew allowance), and `.waiting` ones (never submitted) always stay. Resets the event sequence
    /// watermark and any in-flight turn bookkeeping.
    public mutating func replaceHistory(_ rows: [RawMessage]) {
        replaceHistory(ProjectedHistory(rows: rows))
    }

    /// `replaceHistory(_:)` for rows that were projected earlier, off the main actor (see `ProjectedHistory`): only the
    /// merge with the local messages is left to do.
    public mutating func replaceHistory(_ history: ProjectedHistory) {
        let projected = history.items
        items = projected + localMessagesKept(among: items[...], against: projected)
        lastSeq = nil
        turn = nil
        replyStartID = nil
        awaitsReplyStart = false
    }

    /// The local user messages among `candidates` that the stored `projected` items do not hold, and that therefore stay.
    private func localMessagesKept(among candidates: ArraySlice<TranscriptItem>, against projected: [TranscriptItem]) -> [TranscriptItem] {
        var historyUsers = Self.storedUsers(in: projected)
        let skew: TimeInterval = 300
        return candidates.filter { item in
            // A row of the stored history (`row-N`, a steer row too) is not a local message: the new history has the final word.
            guard case let .user(message) = item, !message.id.hasPrefix("row-"), message.delivery != .sent else { return false }
            // Never submitted (the outbox): nothing the server stored can be it, not even a row with the same text.
            if message.delivery == .waiting { return true }
            guard !message.text.isEmpty, let sentAt = message.timestamp else { return true }
            guard let match = Self.storedMatch(of: message, sentAt: sentAt, among: historyUsers, skew: skew) else { return true }
            if match.consumes { historyUsers.remove(at: match.index) }
            return false
        }
    }

    /// Another client rewrote the history (an edit, a rewind) and the turn it started runs here. `history` is the whole stored
    /// transcript (the caller read all of it): its rows replace what stands before the turn, up to and including the turn's own
    /// message, which is the newest stored user message this transcript does not hold (the gateway writes it at submit, before the
    /// turn runs; a steer row is no turn's message). The turn's output so far stays after it, as the events built it, and what the
    /// store already holds of that reply is left out (the events carry it). Nothing waits for the turn's end, so a reader never sees
    /// the old turns above the new reply. Returns `false`, changing nothing, when there is nothing to place by: no turn that this
    /// transcript saw start and that still runs, or no stored user message that is new here.
    @discardableResult
    public mutating func replaceHistoryBeneathRunningTurn(from history: ProjectedHistory, at now: Date = Date()) -> Bool {
        guard isRunning, let running = turn else { return false }
        let present = Set(items.map(\.id))
        guard let own = history.items.lastIndex(where: { item in
            if case let .user(message) = item { !present.contains(item.id) && message.delivery != .steered } else { false }
        }), case let .user(message) = history.items[own] else { return false }
        let stored = Array(history.items[...own])
        let start = min(running.startIndex, items.count)
        let kept = localMessagesKept(among: items[..<start], against: stored)
        let output = Array(items[start...])
        items = stored + kept + output
        turn?.startIndex = stored.count + kept.count
        if message.delivery == .sent, let sentAt = message.timestamp { anchorTurnStart(sentAt, source: .userMessage, now: now) }
        return true
    }

    // MARK: - Local user messages

    public mutating func appendLocalUserMessage(
        id: String, text: String, attachments: [MessageAttachment], at: Date, delivery: UserMessage.Delivery = .sending
    ) {
        guard !items.contains(where: { $0.id == id }) else { return }
        items.append(.user(UserMessage(id: id, text: text, attachments: attachments, timestamp: at, delivery: delivery)))
        beginsReply()
    }

    /// `restampedAt`: a message that waited in the outbox leaves now, and its time is when it left (the turn's clock counts from
    /// the message, and time spent waiting for the connection is not time the agent worked).
    public mutating func updateDelivery(of id: String, to delivery: UserMessage.Delivery, restampedAt date: Date? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }), case var .user(message) = items[index] else { return }
        message.delivery = delivery
        if let date { message.timestamp = date }
        items[index] = .user(message)
    }

    // MARK: - Messages another client sent

    /// What `adoptStoredUserMessages` found.
    public enum StoredUserSync: Equatable, Sendable {
        /// The transcript holds every user message the stored rows hold.
        case upToDate
        /// The newest user message was missing (another client sent it) and now stands in front of the running turn's output.
        case adopted
        /// More is missing, or no turn runs to place it by: only the whole stored history says where things go.
        case needsReload
    }

    /// The gateway fans a session's events out to every client attached to it, but the user message that starts a turn is
    /// no event (`message.start` carries a turn id only): a turn another client sent streams into this transcript without
    /// the message that asked for it. This puts that message (its text and its attachments) where the turn's output starts,
    /// from the stored rows read after `message.start` (the gateway writes the row at submit, before the turn runs).
    ///
    /// A stored user message counts as known by its row id (`row-N` item, or a row id the caller knows from a submit receipt),
    /// else by a local message with the same text that is not older than the stored one minus a clock-skew allowance (the
    /// rule of `replaceHistory`). Only the turn that is running is placed here; anything else missing asks for a reload.
    /// The turn counted from the moment this device first saw it run; the message's own time is the better start (the gateway
    /// writes the row at submit), so it takes over, unless the gateway already named the start.
    public mutating func adoptStoredUserMessages(
        from history: ProjectedHistory, knownRowIDs: Set<Int> = [], tailIsComplete: Bool = false, at now: Date = Date()
    ) -> StoredUserSync {
        if holdsUserRowsStoredHistoryLacks(history, tailIsComplete: tailIsComplete) { return .needsReload }
        let present = Set(items.map(\.id))
        var local: [LocalUser] = items.compactMap { item in
            guard case let .user(message) = item, !message.id.hasPrefix("row-") else { return nil }
            return LocalUser(text: message.text, timestamp: message.timestamp, isSteer: message.delivery.isSteer)
        }
        let skew: TimeInterval = 300
        var missing: [UserMessage] = []
        for item in history.items {
            guard case let .user(message) = item, !present.contains(message.id) else { continue }
            if let row = Self.rowNumber(of: message.id), knownRowIDs.contains(row) { continue }
            let stored = message.timestamp ?? .distantFuture
            let isSteerRow = message.delivery == .steered
            let matches = { (entry: LocalUser) in
                stored >= (entry.timestamp ?? .distantPast).addingTimeInterval(-skew)
                    && (entry.text == message.text || (isSteerRow && entry.isSteer && SteerMarker.carries(message.text, entry.text)))
            }
            if let match = local.firstIndex(where: matches) {
                // A steer row carries every steer taken at its boundary: it stays to match the next one.
                if !isSteerRow || local[match].text == message.text { local.remove(at: match) }
                continue
            }
            missing.append(message)
        }
        guard let message = missing.first else { return .upToDate }
        let newest = history.items.last { if case .user = $0 { true } else { false } }
        guard isRunning, missing.count == 1, newest?.id == message.id else { return .needsReload }
        let index = min(turn?.startIndex ?? items.count, items.count)
        items.insert(.user(message), at: index)
        if var current = turn {
            current.startIndex = index + 1
            turn = current
        }
        if message.delivery == .sent, let sentAt = message.timestamp { anchorTurnStart(sentAt, source: .userMessage, now: now) }
        return .adopted
    }

    /// A local user message as the matching against stored rows sees it.
    private struct LocalUser {
        var text: String
        var timestamp: Date?
        var isSteer: Bool
    }

    // MARK: - Steers

    /// A steer that the stored rows show as taken in, and the stored row that holds it.
    public struct SteerSettlement: Equatable, Sendable {
        public var localID: String
        public var storedID: String
    }

    /// The gateway sends no event when a running turn takes a steer in; it stores the text as a steer row at that moment.
    /// So a `.steering` message becomes `.steered` once the stored rows hold a steer row that carries its text and that the
    /// transcript does not show yet. Returns what was settled (the caller keeps the rows' views and row ids).
    @discardableResult
    public mutating func settleSteers(from history: ProjectedHistory) -> [SteerSettlement] {
        let present = Set(items.map(\.id))
        let stored = history.items.compactMap { item -> UserMessage? in
            guard case let .user(message) = item, message.delivery == .steered, !present.contains(message.id) else { return nil }
            return message
        }
        guard !stored.isEmpty else { return [] }
        let skew: TimeInterval = 300
        var settled: [SteerSettlement] = []
        for index in items.indices {
            guard case var .user(message) = items[index], message.delivery == .steering, !message.id.hasPrefix("row-") else { continue }
            let earliest = (message.timestamp ?? .distantPast).addingTimeInterval(-skew)
            let carrier = stored.first {
                ($0.timestamp ?? .distantFuture) >= earliest && SteerMarker.carries($0.text, message.text)
            }
            guard let row = carrier else { continue }
            message.delivery = .steered
            items[index] = .user(message)
            settled.append(SteerSettlement(localID: message.id, storedID: row.id))
        }
        return settled
    }

    /// The turn ended and a steer is still `.steering`: it was not taken in. A stopped turn drops it (the gateway clears the
    /// pending steer on interrupt): `.failed`, with a Retry. Otherwise the gateway runs it as the next turn (a steer left over at
    /// the end of a turn is queued as the next prompt): `.queued` until that turn starts, `.sent` when it already has. A turn
    /// that began after the one the steer was sent into has it, running or not: the stored rows are read before a turn's end
    /// is settled, and on a slow server that read outlasts the whole next turn, whose start would have flipped `.queued` to
    /// `.sent` and has gone by. Returns the ids of the messages it settled.
    @discardableResult
    public mutating func finalizeSteers(interrupted: Bool) -> [String] {
        var finalized: [String] = []
        for index in items.indices {
            guard case var .user(message) = items[index], message.delivery == .steering else { continue }
            message.delivery = interrupted
                ? .failed("The turn was stopped before it took this message.")
                : (isRunning || turnCounter > (message.steerTurn ?? turnCounter) ? .sent : .queued)
            items[index] = .user(message)
            finalized.append(message.id)
        }
        return finalized
    }

    /// Whether a steer waits for the turn to take it.
    public var hasSteeringMessage: Bool {
        items.contains { if case let .user(message) = $0 { message.delivery == .steering } else { false } }
    }

    // MARK: - Turn state

    /// `setRunning(false)` is idempotent: it settles streaming output and fails tools that never got a result
    /// (including a dangling call at the tail of history), so call it unconditionally after attaching an idle session.
    ///
    /// A turn that is found running (`running`) starts counting from the best start known: `serverStart` (the resume's
    /// `turn_started_at`), else the time of the newest user message (the stored row the turn answers: the gateway writes it
    /// at submit), else `at`. Only a turn that was not running yet takes the stored message; one this transcript already
    /// counted keeps its clock unless the server names the start.
    public mutating func setRunning(_ running: Bool, at: Date, serverStart: Date? = nil) {
        if running {
            let starting = !isRunning
            if starting { beginClock(at: at) }
            isRunning = true
            settled = false
            if let serverStart {
                anchorTurnStart(serverStart, source: .server, now: at)
            } else if starting, let sent = newestUserMessageTime(now: at) {
                anchorTurnStart(sent, source: .userMessage, now: at)
            }
        } else {
            settleEverything(runningToolStatus: .failed, at: at)
            endTurn()
        }
    }

    /// Moves the running turn's start to `date` when `source` is at least as trusted as the one it has. A time in the future
    /// (the server's clock ahead of this device's) counts as `now`, so a timer never shows a negative age; a stored message
    /// never moves a start that was seen live to a later time (the turn cannot have begun after this device saw it run).
    public mutating func anchorTurnStart(_ date: Date, source: TurnStartSource, now: Date) {
        guard isRunning, source >= (turnStartSource ?? .firstEvent) else { return }
        var start = min(date, now)
        if source == .userMessage, turnStartSource == .firstEvent, let seen = turnStartedAt { start = min(start, seen) }
        turnStartedAt = start
        turnStartSource = source
    }

    private mutating func beginClock(at now: Date) {
        turnStartedAt = now
        turnStartSource = .firstEvent
    }

    /// How old the message in front of a turn that has just begun may be for the turn to be the one that answers it. A message
    /// the server took long ago and never answered is not what a turn that begins now is about.
    private static let answeredMessageWindow: TimeInterval = 300

    /// The time of the message a turn that has just begun answers: the newest item is that user message (nothing came after
    /// it yet) and it is recent. After another client's message, or an auto-continued turn, the newest item is the previous
    /// reply and there is no such message.
    private func precedingUserMessageTime(now: Date) -> Date? {
        guard case let .user(message)? = items.last, message.delivery == .sent || message.delivery == .sending,
              let sentAt = message.timestamp, now.timeIntervalSince(sentAt) < Self.answeredMessageWindow else { return nil }
        return sentAt
    }

    /// How old the stored message a running turn is found to answer may be: past that it is not taken for the turn's start (a
    /// turn that began with no message of its own, an auto-continued one, would otherwise count from a day-old row).
    private static let storedStartWindow: TimeInterval = 24 * 3600

    /// The time of the newest user message the server holds as sent (not a steer, not held back for the next turn, not
    /// failed): the one the running turn answers, for a turn found in the middle (a resume). A chat that ends with a finished
    /// reply shows no turn in flight (the stored rows hold no message of this one), so it has none.
    private func newestUserMessageTime(now: Date) -> Date? {
        if case .assistant? = items.last { return nil }
        for item in items.reversed() {
            guard case let .user(message) = item, message.delivery == .sent || message.delivery == .sending else { continue }
            guard let sentAt = message.timestamp, now.timeIntervalSince(sentAt) < Self.storedStartWindow else { return nil }
            return sentAt
        }
        return nil
    }

    private mutating func endTurn() {
        isRunning = false
        statusText = nil
        providerWait = nil
        turnStartedAt = nil
        turnStartSource = nil
        turn = nil
        settled = true
    }

    private mutating func setStatus(_ text: String?, _ kind: StatusKind) {
        guard let text, !text.isEmpty else {
            statusText = nil
            statusKind = .server
            return
        }
        statusText = text
        statusKind = kind
    }

    // MARK: - Server requests

    /// A connection operation is one card that moves: a later frame of the same operation (`connection.update`) replaces
    /// its rows in place (an older or repeated frame changes nothing) and its settlement removes it. Every other request
    /// is kept as it first arrived.
    public mutating func receive(_ request: ServerRequest) {
        if case let .connection(frame) = request {
            guard let index = pendingRequests.firstIndex(where: { $0.id == frame.id }) else {
                if !frame.isSettled { pendingRequests.append(request) }
                return
            }
            guard case let .connection(current) = pendingRequests[index], let next = current.updated(by: frame) else { return }
            if next.isSettled {
                pendingRequests.remove(at: index)
            } else {
                pendingRequests[index] = .connection(next)
            }
            return
        }
        guard !pendingRequests.contains(where: { $0.id == request.id }) else { return }
        pendingRequests.append(request)
    }

    public mutating func resolveRequest(id: String) {
        pendingRequests.removeAll { $0.id == id }
    }

    /// Replaces the pending list with the server's authoritative `open_requests` (after `session.resume`).
    public mutating func replacePendingRequests(_ requests: [ServerRequest]) {
        pendingRequests = []
        for request in requests { receive(request) }
    }

    // MARK: - Live events

    public mutating func apply(_ event: GatewayEvent, at now: Date) {
        if let seq = event.seq {
            if let lastSeq, seq <= lastSeq { return }
            lastSeq = seq
        }
        trackProviderWait(event.kind)

        switch event.kind {
        case let .messageStart(turnID):
            startTurnFromEvent(turnID: turnID, at: now)

        case let .thinkingStatus(text):
            guard isRunning else { return }
            setStatus(text, StatusKind.ofThinkingFrame(text))

        case let .statusUpdate(_, text):
            guard isRunning else { return }
            setStatus(text, .server)

        case let .reasoningDelta(text):
            guard !settled else { return }
            appendReasoning(text, at: now)

        case let .reasoningAvailable(text):
            guard !settled else { return }
            settleReasoning(with: text, at: now)

        case let .toolGenerating(name):
            guard isRunning else { return }
            setStatus("\(ToolPresentation.presentVerb(forToolNamed: name)) \(name)…", .tool)

        case let .toolStart(start):
            guard !settled else { return }
            startTool(start, at: now)

        case let .toolProgress(_, message, _):
            guard isRunning, let message, !message.isEmpty else { return }
            setStatus(message, .tool)

        case let .toolComplete(completion):
            guard !settled else { return }
            completeTool(completion, at: now)

        case let .messageDelta(text, segment, turnID):
            guard !settled else { return }
            appendAssistantDelta(text, segment: segment, turnID: turnID, offset: event.offset, at: now)

        case let .messageInterim(text):
            guard !settled else { return }
            appendInterim(text, at: now)

        case let .messageComplete(completion):
            if settled, let row = completion.finalAssistantRowID, row == lastCompletedRowID { return }
            finishTurn(completion, at: now)

        case let .error(message):
            settleEverything(runningToolStatus: .failed, at: now)
            appendNotice(.error, message)
            endTurn()

        case let .sessionInfo(_, _, running, _, _, turnStartedAt):
            if running == false, isRunning { setRunning(false, at: now) }
            // The gateway names the running turn's start in every `session.info` it sends while the turn runs: the one clock.
            if running == true, let turnStartedAt { anchorTurnStart(turnStartedAt, source: .server, now: now) }

        case let .requestCancelled(requestID):
            resolveRequest(id: requestID)

        case let .approvalCancelled(requestIDs):
            cancelApprovals(requestIDs)

        case .gatewayReady, .sessionTitle, .sessionsChanged, .cronChanged, .sideComplete, .sessionControl, .subagent, .unknown:
            break
        }
    }

    /// The caller pre-filters events by runtime session, so every pending approval belongs to the event's session.
    private mutating func cancelApprovals(_ requestIDs: [String]) {
        pendingRequests.removeAll { $0.isWithdrawn(byQueueIDs: requestIDs, sessionID: nil) }
    }

    // MARK: - Turn helpers

    private mutating func startTurnFromEvent(turnID: String?, at now: Date) {
        // A redelivered start of the turn that just ended must not reopen it.
        if settled, let turnID, turnID == lastCompletedTurnID { return }
        if let turnID, turn?.turnID == turnID {
            // Same turn announced again (replay / second socket): keep going.
            if !isRunning { beginClock(at: now) }
            isRunning = true
            settled = false
            statusText = nil
            return
        }
        sealStreaming(at: now)
        consumeQueuedMessages()
        startTurn(turnID: turnID)
        let starting = !isRunning
        if starting { beginClock(at: now) }
        isRunning = true
        settled = false
        statusText = nil
        // The message this device sent is on screen with its own time (the status line already counts from it): the turn counts
        // from there too, so the timer does not step back when the server's start arrives.
        if starting, let sent = precedingUserMessageTime(now: now) { anchorTurnStart(sent, source: .userMessage, now: now) }
    }

    private mutating func startTurn(turnID: String? = nil) {
        turnCounter += 1
        turn = Turn(number: turnCounter, turnID: turnID, startIndex: items.count)
        beginsReply()
    }

    /// A message or a turn begins here: the first assistant bubble that comes after it is the reply start.
    private mutating func beginsReply() {
        replyStartID = nil
        awaitsReplyStart = true
    }

    /// An assistant bubble was created: the first one since the newest message or turn began is the reply start.
    private mutating func noteReplyStart(_ id: String) {
        guard awaitsReplyStart else { return }
        awaitsReplyStart = false
        replyStartID = id
    }

    /// Events can arrive without `message.start` (resumed mid-turn); begin a turn lazily.
    private mutating func ensureTurn(at now: Date) {
        if turn == nil { startTurn() }
        if !isRunning {
            isRunning = true
            beginClock(at: now)
            if let sent = precedingUserMessageTime(now: now) { anchorTurnStart(sent, source: .userMessage, now: now) }
        }
    }

    private mutating func nextID(_ kind: String) -> String {
        guard var current = turn else { return "live-\(kind)-\(items.count)" }
        defer { turn = current }
        current.itemCounter += 1
        return "live-\(current.number)-\(kind)-\(current.itemCounter)"
    }

    private mutating func appendNotice(_ kind: TranscriptNotice.Kind, _ message: String) {
        noticeCounter += 1
        items.append(.notice(TranscriptNotice(id: "notice-\(noticeCounter)", kind: kind, message: message)))
    }

    /// Seals every streaming reasoning block / assistant segment (tools untouched).
    private mutating func sealStreaming(at now: Date) {
        for index in items.indices {
            switch items[index] {
            case var .reasoning(block) where block.isStreaming:
                block.isStreaming = false
                block.duration = block.startedAt.map { max(0, now.timeIntervalSince($0)) }
                items[index] = .reasoning(block)
            case var .assistant(message) where message.isStreaming:
                message.isStreaming = false
                items[index] = .assistant(message)
            default:
                break
            }
        }
    }

    /// Seals streaming output and settles tools still running.
    private mutating func settleEverything(runningToolStatus: ToolActivity.Status, at now: Date) {
        sealStreaming(at: now)
        for index in items.indices {
            guard case var .tool(tool) = items[index], tool.status == .running else { continue }
            tool.status = runningToolStatus
            if tool.duration == nil { tool.duration = tool.startedAt.map { max(0, now.timeIntervalSince($0)) } }
            items[index] = .tool(tool)
        }
    }

    private mutating func sealLastAssistant() {
        guard let last = items.indices.last, case var .assistant(message) = items[last], message.isStreaming else { return }
        message.isStreaming = false
        items[last] = .assistant(message)
    }

    private mutating func sealReasoning(at now: Date) {
        guard let last = items.indices.last, case var .reasoning(block) = items[last], block.isStreaming else { return }
        block.isStreaming = false
        block.duration = block.startedAt.map { max(0, now.timeIntervalSince($0)) }
        items[last] = .reasoning(block)
    }

    private var turnItems: ArraySlice<TranscriptItem> {
        guard let turn else { return [] }
        return items[min(turn.startIndex, items.count)...]
    }
}

/// Where a running turn's start time came from, least trusted first (see `ChatTranscript.turnStartedAt`).
public enum TurnStartSource: Int, Comparable, Sendable {
    /// The moment this device first saw the turn run (`message.start`, or the first content of a turn nobody announced).
    case firstEvent
    /// The time of the user message that began the turn: the stored row, or this device's own send.
    case userMessage
    /// `turn_started_at`, as the gateway reports it (`session.resume`, `session.info`).
    case server

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension ChatTranscript {
    // MARK: - Reasoning

    private mutating func appendReasoning(_ text: String, at now: Date) {
        guard !text.isEmpty else { return }
        ensureTurn(at: now)
        if let last = items.indices.last, case var .reasoning(block) = items[last], block.isStreaming {
            items[last] = Self.placeholder   // drop the array's reference so the append below is in place
            block.text += text
            items[last] = .reasoning(block)
            return
        }
        sealLastAssistant()
        let block = ReasoningBlock(id: nextID("reasoning"), text: text, isStreaming: true, startedAt: now, duration: nil)
        items.append(.reasoning(block))
    }

    private mutating func settleReasoning(with text: String, at now: Date) {
        guard !text.isEmpty else { return }
        ensureTurn(at: now)
        if let last = items.indices.last, case var .reasoning(block) = items[last], block.isStreaming {
            block.text = text
            block.isStreaming = false
            block.duration = block.startedAt.map { max(0, now.timeIntervalSince($0)) }
            items[last] = .reasoning(block)
            return
        }
        let hasReasoning = turnItems.contains { if case .reasoning = $0 { true } else { false } }
        guard !hasReasoning else { return }
        sealLastAssistant()
        items.append(.reasoning(ReasoningBlock(id: nextID("reasoning"), text: text, isStreaming: false)))
    }

    // MARK: - Tools

    private func toolIndex(_ id: String) -> Int? {
        items.lastIndex { $0.id == id }
    }

    private mutating func startTool(_ start: ToolStart, at now: Date) {
        ensureTurn(at: now)
        sealReasoning(at: now)
        sealLastAssistant()
        statusText = nil
        let id = start.toolID.isEmpty ? nextID("tool") : "tool-\(start.toolID)"
        if let index = toolIndex(id), case var .tool(tool) = items[index] {
            tool.name = start.name
            tool.context = start.context ?? tool.context
            tool.arguments = start.args ?? tool.arguments
            tool.status = .running
            items[index] = .tool(tool)
            return
        }
        items.append(.tool(ToolActivity(
            id: id, name: start.name, context: start.context, arguments: start.args, status: .running, startedAt: now
        )))
    }

    private mutating func completeTool(_ completion: ToolCompletion, at now: Date) {
        ensureTurn(at: now)
        statusText = nil
        let id = completion.toolID.isEmpty ? nextID("tool") : "tool-\(completion.toolID)"
        let status = ToolResultClassifier.status(for: completion.result)
        if let index = toolIndex(id), case var .tool(tool) = items[index] {
            if !completion.name.isEmpty { tool.name = completion.name }
            tool.arguments = completion.args ?? tool.arguments
            tool.result = completion.result
            tool.inlineDiff = completion.inlineDiff ?? tool.inlineDiff
            tool.status = status
            tool.duration = completion.duration ?? tool.startedAt.map { max(0, now.timeIntervalSince($0)) }
            items[index] = .tool(tool)
            return
        }
        sealReasoning(at: now)
        sealLastAssistant()
        items.append(.tool(ToolActivity(
            id: id, name: completion.name, context: nil, arguments: completion.args, result: completion.result,
            status: status, startedAt: nil, duration: completion.duration, inlineDiff: completion.inlineDiff
        )))
    }

    // MARK: - Assistant text

    private mutating func appendAssistantDelta(_ text: String?, segment: Int?, turnID: String?, offset: Int?, at now: Date) {
        ensureTurn(at: now)
        if turn?.turnID == nil { turn?.turnID = turnID }
        sealReasoning(at: now)
        guard let text else {
            sealLastAssistant()
            return
        }
        guard !text.isEmpty else { return }

        if let segment, let current = turn?.segment, segment != current {
            sealLastAssistant()
            turn?.serverSealed = true
        }
        if let segment { turn?.segment = segment }

        // Drop the prefix of a re-sent delta that was already applied (offsets count UTF-16 units).
        let key = segment ?? -1
        let applied = turn?.applied[key] ?? 0
        var fresh = Substring(text)
        if let offset {
            if offset < applied {
                let skip = applied - offset
                let units = text.utf16
                if skip >= units.count { return }
                let cut = units.index(units.startIndex, offsetBy: skip)
                guard let start = cut.samePosition(in: text) else { return }   // never split a surrogate pair
                fresh = text[start...]
            }
            turn?.applied[key] = max(applied, offset + text.utf16.count)
        } else {
            turn?.applied[key] = applied + text.utf16.count
        }
        statusText = nil

        if let last = items.indices.last, case var .assistant(message) = items[last], message.isStreaming {
            items[last] = Self.placeholder   // drop the array's reference so the append below is in place
            message.text.append(contentsOf: fresh)
            items[last] = .assistant(message)
            return
        }
        let leading = fresh.drop { $0.isWhitespace || $0.isNewline }
        guard !leading.isEmpty else { return }
        let id = nextID("assistant")
        noteReplyStart(id)
        items.append(.assistant(AssistantMessage(id: id, text: String(leading), isStreaming: true, timestamp: now)))
    }

    private mutating func appendInterim(_ text: String, at now: Date) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ensureTurn(at: now)
        sealReasoning(at: now)
        turn?.serverSealed = true
        // Redelivered interim of this turn.
        let interimIDs = turn?.interimIDs ?? []
        let duplicate = turnItems.contains { item in
            if case let .assistant(message) = item, interimIDs.contains(message.id) {
                return message.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
            }
            return false
        }
        if duplicate { return }
        if let last = items.indices.last, case var .assistant(message) = items[last], message.isStreaming {
            message.isStreaming = false
            if message.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                turn?.interimIDs.insert(message.id)
                items[last] = .assistant(message)
                return
            }
            items[last] = .assistant(message)
        }
        let id = nextID("assistant")
        turn?.interimIDs.insert(id)
        noteReplyStart(id)
        items.append(.assistant(AssistantMessage(id: id, text: trimmed, isStreaming: false, timestamp: now)))
    }

    /// With interim messages disabled the server streams one cumulative segment across tools, and `message.complete`
    /// repeats all of it. Returns the part of `text` that follows `priors` (the bubbles already shown), or `nil` when
    /// `text` does not start with them.
    private static func remainder(of text: String, after priors: [String]) -> String? {
        var remaining = Substring(text)
        for prior in priors {
            let trimmed = prior.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            remaining = remaining.drop { $0.isWhitespace || $0.isNewline }
            guard remaining.hasPrefix(trimmed) else { return nil }
            remaining = remaining.dropFirst(trimmed.count)
        }
        return remaining.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func finishTurn(_ completion: MessageCompletion, at now: Date) {
        if turn == nil {
            let afterUser = (items.lastIndex { if case .user = $0 { true } else { false } }).map { $0 + 1 } ?? 0
            turnCounter += 1
            turn = Turn(number: turnCounter, turnID: nil, startIndex: afterUser)
            beginsReply()
        }
        sealReasoning(at: now)
        let interim = turn?.interimIDs ?? []
        let serverSealed = turn?.serverSealed ?? false
        var text = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var noticeMessage: String?
        var applyText = !text.isEmpty
        if completion.status == .error {
            noticeMessage = completion.errorMessage ?? (text.isEmpty ? "The turn failed." : text)
            if completion.errorMessage == nil { applyText = false }
        }

        var finalIndex: Int?
        if applyText {
            let slice = turnItems
            let lastTool = slice.lastIndex { if case .tool = $0 { true } else { false } }
            let from = lastTool.map { $0 + 1 } ?? slice.startIndex
            let candidate = (from..<items.endIndex).last { index in
                if case let .assistant(message) = items[index] { return !interim.contains(message.id) }
                return false
            }

            if interim.isEmpty, !serverSealed {
                let priors = slice.indices.compactMap { index -> String? in
                    guard index != candidate, case let .assistant(message) = items[index] else { return nil }
                    return message.text
                }
                if !priors.isEmpty, let rest = Self.remainder(of: text, after: priors) {
                    text = rest
                    applyText = !rest.isEmpty
                }
            }

            if applyText {
                if let index = candidate, case var .assistant(message) = items[index] {
                    message.text = text
                    message.isStreaming = false
                    items[index] = .assistant(message)
                    finalIndex = index
                } else {
                    let id = nextID("assistant")
                    noteReplyStart(id)
                    items.append(.assistant(AssistantMessage(id: id, text: text, isStreaming: false, timestamp: now)))
                    finalIndex = items.count - 1
                }
            } else {
                finalIndex = candidate
            }
        }

        let toolStatus: ToolActivity.Status = completion.status == .complete ? .succeeded : .failed
        settleEverything(runningToolStatus: toolStatus, at: now)

        if let reasoning = completion.reasoning, !reasoning.isEmpty,
           !turnItems.contains(where: { if case .reasoning = $0 { true } else { false } }) {
            let block = ReasoningBlock(id: nextID("reasoning"), text: reasoning, isStreaming: false)
            let at = finalIndex ?? items.count
            items.insert(.reasoning(block), at: at)
            if let current = finalIndex { finalIndex = current + 1 }
        }

        rekeyFinalBubble(at: finalIndex, rowID: completion.finalAssistantRowID)

        switch completion.status {
        case .error: appendNotice(.error, noticeMessage ?? "The turn failed.")
        case .interrupted: items.markStoppedReply(notBefore: turn?.startIndex ?? 0)
        case .complete: break
        }
        lastCompletedTurnID = turn?.turnID
        lastCompletedRowID = completion.finalAssistantRowID
        endTurn()
    }

    /// Gives the final live bubble (and the reasoning block right before it) the ids history projection will use,
    /// so a later `replaceHistory` keeps SwiftUI identity (expanded/collapsed state, scroll position).
    private mutating func rekeyFinalBubble(at index: Int?, rowID: Int?) {
        guard let index, let rowID, index < items.count, case var .assistant(message) = items[index] else { return }
        let newID = "row-\(rowID)"
        guard !items.contains(where: { $0.id == newID }) else { return }
        if replyStartID == message.id { replyStartID = newID }
        message.id = newID
        items[index] = .assistant(message)
        if index > 0, case var .reasoning(block) = items[index - 1], block.id.hasPrefix("live-") {
            let reasoningID = "row-\(rowID)-reasoning"
            if !items.contains(where: { $0.id == reasoningID }) {
                block.id = reasoningID
                items[index - 1] = .reasoning(block)
            }
        }
    }
}

// MARK: - Corrections, rewinding and queued messages

extension ChatTranscript {
    /// A message sent while the turn ran was taken into it (`steered`): it stands where it arrived, after
    /// whatever the turn had shown. Output already on screen is sealed above it, the rest streams in a bubble below it.
    /// Running tools keep running (their rows are updated by id when they finish).
    public mutating func acceptMidTurnMessage(id: String, as delivery: UserMessage.Delivery, at now: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }), case var .user(message) = items[index] else { return }
        message.delivery = delivery
        if delivery == .steering { message.steerTurn = turn?.number ?? turnCounter + 1 }
        items.remove(at: index)
        sealStreaming(at: now)
        items.append(.user(message))
        turn?.serverSealed = true
        beginsReply()
    }

    /// Messages the server held for the next turn went into the turn that just started.
    private mutating func consumeQueuedMessages() {
        for index in items.indices {
            guard case var .user(message) = items[index], message.delivery == .queued else { continue }
            message.delivery = .sent
            items[index] = .user(message)
        }
    }

    /// Drops the user message `id` and everything after it (a rewind: regenerate, edit, undo). Returns the dropped items'
    /// count. Pending requests, the turn in flight and the running state are the caller's to settle.
    @discardableResult
    public mutating func truncate(fromItem id: String) -> Int {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return 0 }
        let dropped = items.count - index
        items.removeSubrange(index...)
        pendingRequests = []
        turn = nil
        replyStartID = nil
        awaitsReplyStart = false
        lastSeq = nil
        return dropped
    }

    /// Removes one local user message (a send that was withdrawn).
    public mutating func removeItem(id: String) {
        items.removeAll { $0.id == id }
    }
}
