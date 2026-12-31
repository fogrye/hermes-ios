import Foundation
import HermesChat
import HermesCore
import HermesGateway
import HermesVoice
import Observation

/// What a voice conversation reads and does in the chat it runs in: the Watch's counterpart of the iPhone's chat model for
/// voice (`ChatViewModel+Voice`). It holds one gateway session (created at the first spoken message for a new chat, resumed
/// at once for an existing one), reduces the session's events into a `ChatTranscript` and answers the approvals and the one
/// question a spoken turn can raise.
@MainActor
@Observable
final class WatchVoiceHost: VoiceTurnHosting {
    /// The turn and the requests of this session (observed: the voice screen follows the approval and the running tool).
    private(set) var transcript = ChatTranscript()
    private(set) var session: LiveSession?
    /// The gateway socket is up.
    private(set) var connected = true
    /// Requests whose answer is on its way (they no longer count as pending).
    private(set) var answering: Set<String> = []

    let gateway: any GatewayServicing
    let profile: String?
    private let overrides: SessionOverrides
    /// The stored session a resumed chat opens.
    private let resumeID: String?
    @ObservationIgnored private(set) var lastSubmitted = ""
    @ObservationIgnored private var creation: Task<LiveSession, any Error>?
    @ObservationIgnored private var pumps: [Task<Void, Never>] = []
    @ObservationIgnored private var reattaching: Task<Bool, Never>?
    /// A message was sent and its turn has not begun: the turn counts as running until it does (or the wait runs out).
    @ObservationIgnored private var submitWindow: (turnCount: Int, until: Date)?
    @ObservationIgnored private var resyncTask: Task<Void, Never>?
    @ObservationIgnored private var resyncAgain = false

    /// The longest a sent message may wait for its turn to begin before the turn is taken as not running.
    private static let startWait: TimeInterval = 30
    private static let resyncGap: Duration = .seconds(2)

    /// A message left for this stored session.
    private let sent: @MainActor (String) -> Void

    init(
        gateway: any GatewayServicing,
        profile: String?,
        overrides: SessionOverrides,
        resuming resumeID: String?,
        sent: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.sent = sent
        self.gateway = gateway
        self.profile = ProfileScope.normalized(profile)
        self.overrides = overrides
        self.resumeID = resumeID
    }

    /// The chat's key, once the session exists (a resumed chat's is known at once).
    var key: SessionKey? {
        if let session { return SessionKey(id: session.storedID, profile: profile) }
        return resumeID.map { SessionKey(id: $0, profile: profile) }
    }

    // MARK: Lifecycle

    /// Starts following the gateway: events, requests and the connection. Call once, before the first request.
    func start() {
        guard pumps.isEmpty else { return }
        let events = gateway.events()
        let requests = gateway.serverRequests()
        let states = gateway.connectionStates()
        pumps = [
            Task { [weak self] in
                for await event in events {
                    guard let self else { return }
                    self.receive(event)
                }
            },
            Task { [weak self] in
                for await request in requests {
                    guard let self else { return }
                    self.receive(request)
                }
            },
            Task { [weak self] in
                var wasConnected = true
                for await state in states {
                    guard let self else { return }
                    let isConnected = state == .connected
                    if connected != isConnected { connected = isConnected }
                    if isConnected, !wasConnected { Task { _ = await self.reattach() } }
                    wasConnected = isConnected
                }
            },
        ]
    }

    func stop() {
        for pump in pumps { pump.cancel() }
        pumps = []
        creation?.cancel()
        resyncTask?.cancel()
        reattaching?.cancel()
    }

    /// A resumed chat attaches now (its open requests and running turn are known before the first word); a new chat has no
    /// session until the first message.
    func openIfNeeded() async throws {
        guard session == nil, let resumeID else { return }
        let live = try await gateway.resumeSession(storedID: resumeID, profile: profile)
        adopt(live)
    }

    private func adopt(_ live: LiveSession) {
        session = live
        transcript.replacePendingRequests(live.openRequests.filter(Self.isAnswerable))
        transcript.setRunning(live.running, at: Date(), serverStart: live.turnStartedAt)
    }

    /// The session, created on first use.
    private func ensureSession() async throws -> LiveSession {
        if let session { return session }
        if let creation { return try await creation.value }
        let gateway = gateway
        let profile = profile
        let overrides = overrides
        let task = Task { try await gateway.createSession(profile: profile, title: nil, hidden: false, overrides: overrides) }
        creation = task
        defer { creation = nil }
        let live = try await task.value
        adopt(live)
        return live
    }

    // MARK: Events

    private func receive(_ event: GatewayEvent) {
        guard let session, event.sessionID == session.runtimeID else { return }
        transcript.apply(event, at: Date())
        if event.kind.movesTurnPastRequest, transcript.pendingRequests.contains(where: { $0.isReportedAsWaiting }) {
            requestsMayBeAnswered()
        }
    }

    private func receive(_ request: ServerRequest) {
        guard Self.isAnswerable(request), request.sessionID == nil || request.sessionID == session?.runtimeID else { return }
        transcript.receive(request)
    }

    /// Only approvals and questions can be answered on the Watch: a password, a connection card or a picker stays open for the
    /// iPhone.
    private static func isAnswerable(_ request: ServerRequest) -> Bool {
        switch request {
        case .approval, .clarify: true
        case .connection, .input, .other: false
        }
    }

    /// An answer given elsewhere (the iPhone, the Lock Screen) sends this session no event: the server settles the request
    /// without a `request.cancel`. When the turn moves on while a request is open, ask the server what it still waits for.
    /// One look at a time, and the next no sooner than `resyncGap` after.
    private func requestsMayBeAnswered() {
        if resyncTask != nil {
            resyncAgain = true
            return
        }
        resyncTask = Task { [weak self] in
            _ = await self?.reattach()
            try? await Task.sleep(for: Self.resyncGap)
            guard let self else { return }
            resyncTask = nil
            if resyncAgain {
                resyncAgain = false
                if !Task.isCancelled { requestsMayBeAnswered() }
            }
        }
    }

    /// Attaches to the session again (after a reconnect, or to learn what the server still waits for): the server's open
    /// requests replace the pending ones. `true` when the server answered.
    @discardableResult
    private func reattach() async -> Bool {
        if let reattaching { return await reattaching.value }
        guard let stored = session?.storedID else { return true }
        let gateway = gateway
        let profile = profile
        let task = Task { () -> Bool in
            do {
                let live = try await gateway.resumeSession(storedID: stored, profile: profile)
                self.apply(reattached: live)
                return true
            } catch {
                return false
            }
        }
        reattaching = task
        let result = await task.value
        reattaching = nil
        return result
    }

    private func apply(reattached live: LiveSession) {
        session = live
        let open = live.openRequests.filter(Self.isAnswerable)
        // A request being answered right now is not asked about again.
        transcript.replacePendingRequests(open.filter { !answering.contains($0.id) })
        if live.running {
            if !transcript.isRunning { transcript.setRunning(true, at: Date(), serverStart: live.turnStartedAt) }
        } else if transcript.isRunning {
            transcript.setRunning(false, at: Date())
        }
    }

    // MARK: VoiceTurnHosting

    var isTurnRunning: Bool {
        if transcript.isRunning { return true }
        if let window = submitWindow, transcript.turnCount == window.turnCount, Date() < window.until { return true }
        return false
    }

    var isConnected: Bool { connected }

    var pendingInput: VoicePendingInput {
        let pending = unansweredRequests
        if pending.isEmpty { return .none }
        return pending.count == 1 && singleClarify != nil ? .question : .approval
    }

    var pendingApproval: VoiceApprovalPrompt? {
        guard let request = pendingApprovalRequest else { return nil }
        // The Watch offers Allow once and Deny only, by tap and by voice.
        return VoiceApprovalPrompt(id: request.id, summary: Self.spokenSummary(of: request), choices: [.once, .deny])
    }

    func answerApproval(_ choice: ApprovalChoice, requestID: String) -> Bool {
        guard !answering.contains(requestID),
              let pending = transcript.pendingRequests.first(where: { $0.id == requestID }),
              case let .approval(request) = pending
        else { return false }
        answering.insert(requestID)
        let gateway = gateway
        Task {
            do {
                try await gateway.answer(request, choice: choice)
                self.transcript.resolveRequest(id: requestID)
            } catch {
                // The card comes back: the answer can be given again.
                self.answering.remove(requestID)
            }
        }
        return true
    }

    func replySegments() -> [VoiceReplySegment] {
        let items = transcript.items
        let start = items.lastIndex { if case .user = $0 { true } else { false } }.map { $0 + 1 } ?? 0
        var segments: [VoiceReplySegment] = []
        for case let .assistant(message) in items[start...] {
            segments.append(VoiceReplySegment(id: message.id, text: message.text, isStreaming: message.isStreaming))
        }
        return segments
    }

    func activeToolLabel() -> String? {
        if case let .tool(tool)? = transcript.items.last, tool.status == .running { return tool.name }
        return nil
    }

    func submit(_ text: String, origin: PromptOrigin) async throws {
        if pendingInput == .question, let (request, question) = singleClarify {
            try await answer(request, question: question, with: text)
            return
        }
        let live: LiveSession
        do {
            live = try await ensureSession()
        } catch {
            throw WatchVoiceError(reason: WatchVoiceText.describe(error))
        }
        lastSubmitted = text
        let id = "watch-\(UUID().uuidString)"
        let submissionID = SubmissionID.make()
        let turnsBefore = transcript.turnCount
        submitWindow = (turnsBefore, Date().addingTimeInterval(Self.startWait))
        transcript.appendLocalUserMessage(id: id, text: text, attachments: [], at: Date())
        do {
            let receipt = try await send(text, origin: origin, submissionID: submissionID, runtimeID: live.runtimeID)
            transcript.updateDelivery(of: id, to: receipt.status == .queued ? .queued : .sent)
            sent(live.storedID)
        } catch {
            // No answer came: the server may have it all the same, and then its turn is this phone's.
            switch error as? GatewayError {
            case .timeout, .closed: sent(live.storedID)
            default: break
            }
            let reason = WatchVoiceText.describe(error)
            submitWindow = nil
            transcript.updateDelivery(of: id, to: .failed(reason))
            throw WatchVoiceError(reason: reason)
        }
    }

    /// `prompt.submit`; when the session is gone (the socket was replaced and the server forgot this attachment) it attaches
    /// again and sends the same message once more under the same submission id (the server admits it once).
    private func send(_ text: String, origin: PromptOrigin, submissionID: String, runtimeID: String) async throws -> SubmitReceipt {
        do {
            return try await gateway.submit(runtimeID: runtimeID, text: text, origin: origin, submissionID: submissionID)
        } catch {
            guard await reattach(), let renewed = session?.runtimeID else { throw error }
            return try await gateway.submit(runtimeID: renewed, text: text, origin: origin, submissionID: submissionID)
        }
    }

    func interrupt() async {
        guard let runtimeID = session?.runtimeID else { return }
        submitWindow = nil
        try? await gateway.interrupt(runtimeID: runtimeID)
    }

    /// There is no message field on the Watch: words that could not go out are dropped.
    func park(_ text: String) {}

    func liveSeedHistory() -> [VoiceLiveHistoryMessage] { [] }

    // MARK: Requests

    private var unansweredRequests: [ServerRequest] {
        transcript.pendingRequests.filter { !answering.contains($0.id) }
    }

    /// The first approval waiting for an answer.
    var pendingApprovalRequest: ApprovalRequest? {
        for case let .approval(request) in transcript.pendingRequests where !answering.contains(request.id) { return request }
        return nil
    }

    private var singleClarify: (ClarifyRequest, ClarifyQuestion)? {
        let pending = unansweredRequests
        guard pending.count == 1, case let .clarify(request) = pending[0], request.questions.count == 1 else { return nil }
        return (request, request.questions[0])
    }

    private func answer(_ request: ClarifyRequest, question: ClarifyQuestion, with text: String) async throws {
        answering.insert(request.id)
        do {
            try await gateway.answer(request, answers: [question.id: text])
            transcript.resolveRequest(id: request.id)
        } catch {
            answering.remove(request.id)
            throw WatchVoiceError(reason: WatchVoiceText.describe(error))
        }
    }

    // MARK: Captions

    /// The end of the reply as plain text for the caption (the screen shows a few lines of it).
    func replyCaption() -> String {
        let limit = 400
        var pieces: [String] = []
        var size = 0
        for segment in replySegments().reversed() where !segment.text.isEmpty {
            pieces.append(segment.text)
            size += segment.text.utf8.count
            if size >= limit { break }
        }
        var text = pieces.reversed().joined(separator: "\n\n")
        if text.utf8.count > limit * 2 {
            text = String(text.suffix(limit))
            if let space = text.firstIndex(where: \.isWhitespace) { text = String(text[space...]) }
        }
        return SpeechText.sanitize(text)
    }

    /// What an approval asks, as a short phrase that completes "Hermes wants to …" when it is read aloud.
    static func spokenSummary(of approval: ApprovalRequest) -> String {
        let limit = 80
        let description = approval.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let tool = approval.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let first = approval.command.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        var line = first.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") } ?? ""
        if line.count > limit {
            let cut = line.prefix(limit)
            line = String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut)
        }
        let action: String
        if !line.isEmpty {
            action = String(localized: "run the command \(line)", bundle: .module)
        } else if !tool.isEmpty {
            action = String(localized: "use \(tool)", bundle: .module)
        } else {
            return description.isEmpty ? String(localized: "continue", bundle: .module) : description
        }
        return description.isEmpty ? action : String(localized: "\(action) (\(description))", bundle: .module)
    }
}

extension GatewayEvent.Kind {
    /// The session did something a turn blocked on an open request cannot do: another client answered it.
    fileprivate var movesTurnPastRequest: Bool {
        switch self {
        case .toolStart, .toolComplete, .messageDelta, .messageInterim, .messageComplete, .reasoningDelta, .error: true
        case let .sessionInfo(_, _, running, _, _, _): running == false
        default: false
        }
    }
}

struct WatchVoiceError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// What the voice screen says when it cannot go on.
enum WatchVoiceText {
    static var muted: String { String(localized: "Hermes can't hear you until you unmute.", bundle: .module) }
    static var paused: String { String(localized: "A call or another app took the microphone.", bundle: .module) }
    static var microphoneStopped: String { String(localized: "The microphone stopped working.", bundle: .module) }
    static var offline: String {
        String(localized: "Can't reach your Hermes server. Check Wi-Fi or cellular.", bundle: .module)
    }

    static func describe(_ error: any Error) -> String {
        if let gateway = error as? GatewayError {
            switch gateway {
            case let .rpc(_, message), let .decoding(message): return message.isEmpty ? offline : message
            case .notConnected, .timeout, .closed: return offline
            }
        }
        if error is URLError { return offline }
        return error.localizedDescription
    }
}
