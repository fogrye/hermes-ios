import Foundation
import HermesCore
import HermesMedia
import Observation

/// A message the user sent that the log does not hold yet. Its `id` is the idempotency key of `groups.send`: a resend of
/// the same message (after a failure or an uncertain answer) posts once.
nonisolated struct PendingRoomMessage: Identifiable, Equatable {
    enum Phase: Equatable {
        case sending
        /// The call ended without an answer (timeout, lost connection): the message may or may not be posted.
        case uncertain
        case failed(String)
    }

    let id: String
    let threadID: String
    let text: String
    /// The files, kept until the log holds the message (a discarded message gives them back to the composer).
    let files: [PendingAttachment]
    /// What the gateway stored of `files`: set by the first upload, so a resend does not upload them again.
    var stored: [RoomAttachment]?
    var phase: Phase

    /// The id of the log row this message becomes.
    var loggedEventID: String { RoomEvent.loggedUserEventID(forClientID: id) }

    /// What the row shows: the text and the names of the files (their bytes are not compared).
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.threadID == rhs.threadID && lhs.text == rhs.text && lhs.phase == rhs.phase
            && lhs.files.map(\.id) == rhs.files.map(\.id) && lhs.stored == rhs.stored
    }
}

/// One row of the room screen.
nonisolated enum RoomRow: Identifiable, Equatable {
    case user(RoomUserMessage)
    case pending(PendingRoomMessage)
    case member(RoomMemberMessage)
    case notice(RoomNotice)

    var id: String {
        switch self {
        case let .user(message): message.id
        case let .pending(message): "pending:" + message.id
        case let .member(message): message.id
        case let .notice(notice): "notice:" + notice.id
        }
    }
}

/// A member's state for the header and the typing rows.
nonisolated struct RoomMemberStatus: Identifiable, Equatable {
    enum Kind: Equatable {
        case idle
        case queued
        case working(tool: String?, since: Date?)
        case failed(String)
    }

    var member: RoomMember
    var kind: Kind

    var id: String { member.memberID }
    var isBusy: Bool {
        switch kind {
        case .working, .queued: true
        case .idle, .failed: false
        }
    }
}

/// A topic the next message continues instead of starting a new one.
struct RoomReplyTarget: Equatable {
    var threadID: String
    /// The message being replied to, for the composer's chip.
    var excerpt: String
}

/// One room: its transcript, what its members do, and everything the user can do about it. Rooms have no live events on
/// the socket, so the model polls `groups.state` and reads `groups.log` from its last seq while the screen is open.
@MainActor
@Observable
final class RoomViewModel {
    private(set) var room: HostedRoom
    private(set) var rows: [RoomRow] = []
    private(set) var transcript = RoomTranscript(events: [])
    private(set) var driver: RoomDriverStatus?
    private(set) var context: RoomContext?
    private(set) var loadState: LoadState = .idle
    private(set) var pending: [PendingRoomMessage] = []
    /// The room is gone: disbanded here or elsewhere. Nothing can be sent any more.
    private(set) var isGone = false
    private(set) var isStopping = false
    private(set) var isContinuing = false
    /// Pending actions (by id) whose answer is on its way, so a second tap does nothing.
    private(set) var answering: Set<String> = []
    var draft = ""
    /// The files that go with the next message (a share brings them; no more than `RoomAttachment.maxPerMessage`).
    var attachments: [PendingAttachment] = []
    /// Files still being read (`attach(inOrder:)`): Send waits for them.
    var loadingAttachmentCount = 0
    /// Why a file was not taken, shown above the field.
    var attachmentError: String?
    private(set) var replyTarget: RoomReplyTarget?
    var toast: ToastMessage?
    /// Bumped by every message the user sends (the composer, a share): the transcript jumps to the end and follows it until
    /// the first reply reaches the top (`ChatFollowRule`). A message sent again after a failure does not bump it.
    private(set) var sendCount = 0
    /// Where the reader left this group chat, for the transcript's first layout to open on instead of the end (taken by the
    /// transcript once it is used), and whether new content arrived below it while the reader was away.
    var openPosition: TranscriptPosition?
    var unreadBelow = false

    let resolver: RoomMemberResolver

    @ObservationIgnored private let service: any RoomServicing
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let onDisbanded: @MainActor () -> Void
    @ObservationIgnored private var events: [RoomEvent] = []
    @ObservationIgnored private let cache: RoomLogCache?
    /// The newest seq read; the next `groups.log` asks for what follows.
    @ObservationIgnored private var cursor: Int?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var failureStreak = 0
    @ObservationIgnored private var refreshing = false
    /// A refresh was asked for while one was running: it runs once more when that one ends.
    @ObservationIgnored private var refreshAgain = false
    /// Where the reader left rooms (see `RoomViewModel+Position`).
    @ObservationIgnored let positions: TranscriptPositionStore?
    @ObservationIgnored var restoredPosition: TranscriptPosition?
    @ObservationIgnored var didAdoptPosition = false

    /// The first read takes only the newest events, so a long room opens at once.
    nonisolated static let initialWindow = 300
    nonisolated static let busyInterval: Duration = .seconds(2)
    nonisolated static let idleInterval: Duration = .seconds(8)
    nonisolated static let maxBackoff: Duration = .seconds(30)

    init(
        room: HostedRoom,
        service: any RoomServicing,
        resolver: RoomMemberResolver = RoomMemberResolver(bots: nil),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping @Sendable () -> Date = Date.init,
        cache: RoomLogCache? = nil,
        positions: TranscriptPositionStore? = nil,
        onDisbanded: @escaping @MainActor () -> Void = {}
    ) {
        self.room = room
        self.service = service
        self.resolver = resolver
        self.sleep = sleep
        self.now = now
        self.onDisbanded = onDisbanded
        self.cache = cache
        self.positions = positions
        if let entry = cache?.entry(for: room.roomID) {
            events = entry.events
            cursor = entry.cursor
            loadState = .loaded
            rebuild()
            adoptOpeningPosition()
        }
    }

    // MARK: Derived state

    var members: [RoomMember] { room.members }
    var title: String { room.name }

    /// Some member works or is queued, or a message is on its way.
    var isBusy: Bool { (driver?.isActive ?? false) || pending.contains { $0.phase == .sending } }

    /// What waits for the user: approvals of members' commands, stalled attempts to retry, a pause at the cap.
    var approvals: [RoomPendingAction] { driver?.approvals ?? [] }
    var retries: [RoomPendingAction] { driver?.retries ?? [] }
    var pause: RoomPause? { transcript.pause }

    /// Something is asked of the user: shown by the list row and the header.
    var needsYou: Bool { transcript.needsYou || !approvals.isEmpty }

    /// Stop can do something.
    var canStop: Bool { !isGone && !isStopping && (driver?.isActive ?? false) && !(driver?.isStopping ?? false) }

    var canSend: Bool {
        guard !isGone, loadingAttachmentCount == 0 else { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    /// Each member's state, in roster order.
    var memberStatuses: [RoomMemberStatus] {
        let activity = driver?.memberActivity ?? []
        return room.members.map { member in
            let own = activity.filter { $0.memberID == member.memberID }
            if let running = own.first(where: \.isRunning) {
                return RoomMemberStatus(member: member, kind: .working(tool: running.tool, since: running.startedAt))
            }
            if !own.isEmpty { return RoomMemberStatus(member: member, kind: .queued) }
            if let reason = transcript.failures[member.memberID] { return RoomMemberStatus(member: member, kind: .failed(reason)) }
            return RoomMemberStatus(member: member, kind: .idle)
        }
    }

    /// The members working now, for the typing rows.
    var workingMembers: [RoomMemberStatus] { memberStatuses.filter(\.isBusy) }

    /// Who the draft goes to.
    var audience: RoomMentions.Audience { RoomMentions.audience(of: draft, members: room.members) }

    var audienceDescription: String {
        switch audience {
        case .everyone: "Everyone"
        case let .members(picked): picked.map { "@\($0.handle)" }.joined(separator: ", ")
        }
    }

    /// Members the `@word` being typed completes to.
    var mentionSuggestions: [RoomMember] {
        guard let query = RoomMentions.pendingQuery(in: draft) else { return [] }
        return RoomMentions.suggestions(for: query, members: room.members)
    }

    func title(for member: RoomMember) -> String { resolver.title(for: member) }

    func member(id: String) -> RoomMember? { room.member(id: id) }

    // MARK: Reading

    /// Reads the room once: state, then the log from the last seq.
    func open() async {
        if loadState == .idle { loadState = .loading }
        await refreshNow()
    }

    /// Polls while the room is on screen: every couple of seconds while members work, slowly otherwise, and backing off
    /// while the gateway fails.
    func start() {
        guard pollTask == nil, !isGone else { return }
        if loadState == .idle { loadState = .loading }
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled, !isGone {
                await refreshNow()
                do { try await sleep(nextDelay) } catch { return }
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// The delay before the next poll.
    var nextDelay: Duration {
        if failureStreak > 0 {
            let seconds = min(Self.maxBackoff.components.seconds, Self.busyInterval.components.seconds << min(failureStreak, 5))
            return .seconds(seconds)
        }
        return isBusy || !approvals.isEmpty ? Self.busyInterval : Self.idleInterval
    }

    /// One poll step. A call that overlaps a running one (the timer and a send's follow-up) makes it run once more.
    func refreshNow() async {
        guard !isGone else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            await readOnce()
        } while refreshAgain && !isGone && !Task.isCancelled
    }

    private func readOnce() async {
        do {
            let state = try await service.roomState(id: room.roomID)
            let latest = state.room.latestSeq
            if cursor == nil || latest == nil || (latest ?? 0) > (cursor ?? 0) {
                try await readLog(latest: latest)
            }
            // What the members do and what they wrote lands together: a member's typing row leaving one screen update
            // before its message arrives would move the end of the transcript up and down again.
            room = state.room
            driver = state.driver
            if let context = state.context { self.context = context }
            failureStreak = 0
            loadState = .loaded
            rebuild()
            adoptOpeningPosition()
            noteNewContentBelow()
        } catch is CancellationError {
            return
        } catch {
            if RoomFailure.isGone(error) {
                markGone()
                return
            }
            failureStreak += 1
            if loadState != .loaded { loadState = .failed(ErrorText.describe(error, subject: "group chat")) }
        }
    }

    private func readLog(latest: Int?) async throws {
        var since = cursor ?? max(0, (latest ?? 0) - Self.initialWindow)
        while true {
            let page = try await service.roomLog(id: room.roomID, since: since, limit: nil)
            let known = events.last?.seq ?? 0
            events.append(contentsOf: page.events.filter { $0.seq > known })
            since = max(since, page.cursor, page.events.last?.seq ?? 0)
            cursor = since
            if !page.hasMore || page.events.isEmpty { break }
        }
        cache?.store(events, cursor: cursor, for: room.roomID)
    }

    /// The room no longer exists (disbanded here or elsewhere): polling ends, unsent messages go, the owner is told once.
    private func markGone() {
        guard !isGone else { return }
        isGone = true
        stop()
        pending.removeAll()
        rebuild()
        onDisbanded()
    }

    /// Rebuilds what the screen reads from the log and the unconfirmed messages.
    private func rebuild() {
        transcript = RoomTranscript(events: events, maxContinues: driver?.maxContinues)
        let logged = Set(events.lazy.filter { $0.kind == .messageUser }.map(\.eventID))
        pending.removeAll { logged.contains($0.loggedEventID) }
        var rows = transcript.items.map { item -> RoomRow in
            switch item {
            case let .user(message): .user(message)
            case let .member(message): .member(message)
            case let .notice(notice): .notice(notice)
            }
        }
        rows.append(contentsOf: pending.map(RoomRow.pending))
        self.rows = rows
    }

    // MARK: Composing

    /// Seeds the composer with `@handle ` (Desktop's "Reply to @handle"): the next message goes to that member only.
    func replyTo(_ member: RoomMember) {
        let mention = "@\(member.handle) "
        if draft.isEmpty {
            draft = mention
        } else if !draft.hasPrefix(mention) {
            draft = mention + draft
        }
    }

    /// Continues the topic of `threadID` with the next message instead of starting a new one.
    func replyInThread(_ threadID: String, excerpt: String) {
        replyTarget = RoomReplyTarget(threadID: threadID, excerpt: excerpt)
    }

    func cancelThreadReply() { replyTarget = nil }

    /// Completes the `@word` being typed.
    func insertMention(_ member: RoomMember) {
        draft = RoomMentions.completing(draft, with: member.handle)
    }

    // MARK: Actions

    /// Sends the draft and its files: it shows at once as the user's message (unconfirmed) and settles when the log holds it.
    func send() async {
        guard let id = queueDraft() else { return }
        await deliver(id)
    }

    /// The first half of `send`: the draft and the files leave the composer and wait as an unconfirmed message. `nil`
    /// when there is nothing to send.
    func queueDraft() -> String? {
        guard canSend else { return nil }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID().uuidString.lowercased()
        pending.append(PendingRoomMessage(id: id, threadID: replyTarget?.threadID ?? id, text: text, files: attachments, phase: .sending))
        draft = ""
        attachments = []
        attachmentError = nil
        replyTarget = nil
        rebuild()
        sendCount += 1
        return id
    }

    /// Sends an unconfirmed message again with the same id: if the first try was posted after all, nothing doubles.
    func resend(_ id: String) async {
        guard pending.contains(where: { $0.id == id }), !isGone else { return }
        setPhase(.sending, of: id)
        await deliver(id)
    }

    /// Takes an unsent message back into the composer.
    func discard(_ id: String) {
        guard let message = pending.first(where: { $0.id == id }) else { return }
        pending.removeAll { $0.id == id }
        if draft.isEmpty { draft = message.text }
        let held = Set(attachments.map(\.id))
        attachments.insert(contentsOf: message.files.filter { !held.contains($0.id) }, at: 0)
        rebuild()
    }

    /// Where a failed upload is kept (Settings → Diagnostics).
    @ObservationIgnored var uploadFailed: @MainActor (UploadFailure) -> Void = { _ in }
    @ObservationIgnored var attachFailed: @MainActor (any Error) -> Void = { _ in }

    /// Uploads the message's files (once), then posts it.
    func deliver(_ id: String) async {
        guard let message = pending.first(where: { $0.id == id }) else { return }
        var reachedSend = false
        do {
            let stored = try await storedFiles(of: message)
            reachedSend = true
            _ = try await service.sendToRoom(
                id: room.roomID, eventID: message.id, threadID: message.threadID, text: message.text, attachments: stored
            )
            await refreshNow()
        } catch is CancellationError {
            setPhase(reachedSend ? .uncertain : .failed("Sending was interrupted."), of: id)
        } catch {
            if RoomFailure.isGone(error) {
                markGone()
                toast = .error("This group chat no longer exists.")
                return
            }
            let uncertain = reachedSend && Self.isUncertain(error)
            var reason = ErrorText.describe(error, subject: "group chat")
            if !message.files.isEmpty {
                let failure = UploadFailure(
                    stage: reachedSend ? .send : .upload,
                    items: message.files.map { .init(type: $0.mimeType, bytes: $0.data.count) }, error: error
                )
                uploadFailed(failure)
                reason = failure.message
            }
            setPhase(uncertain ? .uncertain : .failed(reason), of: id)
        }
    }

    /// What the gateway holds of the message's files: uploaded one after the other the first time, remembered after.
    private func storedFiles(of message: PendingRoomMessage) async throws -> [RoomAttachment] {
        if let stored = message.stored { return stored }
        var stored: [RoomAttachment] = []
        for original in message.files {
            let file = await AttachmentLoader.fittingSocket(original)
            stored.append(try await service.uploadRoomAttachment(
                id: room.roomID, uploadID: file.id.uuidString.lowercased(), name: Self.uploadName(file.filename),
                mime: file.mimeType, kind: RoomAttachment.kind(forMIME: file.mimeType), data: file.data
            ))
        }
        if let index = pending.firstIndex(where: { $0.id == message.id }) { pending[index].stored = stored }
        return stored
    }

    private static func isUncertain(_ error: any Error) -> Bool {
        switch error as? GatewayError {
        case .timeout, .closed: true
        default: false
        }
    }

    private func setPhase(_ phase: PendingRoomMessage.Phase, of id: String) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[index].phase = phase
        rebuild()
    }

    /// Stop: cancels the running and queued turns and holds the members until someone addresses them again.
    func stopWork() async {
        guard canStop else { return }
        isStopping = true
        defer { isStopping = false }
        do {
            _ = try await service.stopRoom(id: room.roomID)
        } catch {
            report(error)
        }
        await refreshNow()
    }

    /// Continue: one more budget of rounds and messages for the paused discussion.
    func continueDiscussion() async {
        guard let pause, !isContinuing, !isGone else { return }
        isContinuing = true
        defer { isContinuing = false }
        do {
            try await service.continueRoom(id: room.roomID, discussionEventID: pause.discussionEventID)
        } catch {
            report(error)
        }
        await refreshNow()
    }

    /// The user's answer to a member's command approval.
    func answer(_ action: RoomPendingAction, choice: RoomApprovalChoice) async {
        guard !answering.contains(action.id), !isGone else { return }
        guard choice == .deny ? action.allowsDenying : action.allowsApprovingOnce else { return }
        answering.insert(action.id)
        defer { answering.remove(action.id) }
        do {
            try await service.answerRoomApproval(id: room.roomID, action: action, choice: choice)
        } catch {
            // Someone else (or the clock) settled it already: the refresh shows how.
            if !RoomFailure.isStale(error) { report(error) }
        }
        await refreshNow()
    }

    /// Retries a stalled attempt the driver offers.
    func retry(_ action: RoomPendingAction) async {
        guard !answering.contains(action.id), !isGone else { return }
        answering.insert(action.id)
        defer { answering.remove(action.id) }
        do {
            try await service.retryRoomAction(id: room.roomID, action: action)
        } catch {
            if !RoomFailure.isStale(error) { report(error) }
        }
        await refreshNow()
    }

    /// Renames the room; `true` when it was renamed.
    @discardableResult
    func rename(to name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != room.name, !isGone else { return false }
        do {
            room = try await service.renameRoom(id: room.roomID, name: trimmed, eventID: UUID().uuidString.lowercased())
            await refreshNow()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Why `context` cannot be saved, or `nil`.
    func contextProblem(_ context: RoomContext) -> String? {
        if context.notesByteCount > RoomContext.maxNotesBytes { return "The notes are too long (\(context.notesByteCount) of \(RoomContext.maxNotesBytes) bytes)." }
        if context.routing == .lead, context.leadMemberID.flatMap({ room.member(id: $0) }) == nil { return "Pick the lead." }
        return nil
    }

    /// Saves the room's purpose, notes and routing; `true` when saved.
    @discardableResult
    func saveContext(_ new: RoomContext) async -> Bool {
        var trimmed = new
        trimmed.purpose = new.purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        trimmed.notes = new.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = contextProblem(trimmed) {
            toast = .error(problem)
            return false
        }
        guard trimmed != context, !isGone else { return true }
        do {
            context = try await service.setRoomContext(id: room.roomID, context: trimmed, eventID: UUID().uuidString.lowercased())
            await refreshNow()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Disbands the room for every client; `true` when it is gone.
    @discardableResult
    func disband() async -> Bool {
        guard !isGone else { return true }
        do {
            try await service.disbandRoom(id: room.roomID)
        } catch {
            if !RoomFailure.isGone(error) {
                report(error)
                return false
            }
        }
        markGone()
        return true
    }

    private func report(_ error: any Error) {
        if RoomFailure.isGone(error) {
            markGone()
            toast = .error("This group chat no longer exists.")
        } else {
            toast = .error(ErrorText.describe(error, subject: "group chat"))
        }
    }
}
