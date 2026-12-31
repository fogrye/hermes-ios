import Foundation

// Shared contract between HermesGateway (implementation), HermesChat (reducer) and the app.
// Do not change these declarations without coordinating with every consumer.

/// A typed `/api/ws` event notification. `sessionID` is the RUNTIME session id (`params.session_id`).
public struct GatewayEvent: Hashable, Sendable {
    public var sessionID: String?
    public var seq: Int?
    public var kind: Kind
    /// `message.delta` only: UTF-16 offset of the delta inside its `(turn_id, segment)`; used to drop re-sent text.
    public var offset: Int?
    /// The session's token counters: `session.info` (`payload.usage`), `session.usage` and `message.complete` events.
    public var usage: SessionUsage?
    /// A server with session authority stamps the events of a turn with the turn's `execution_generation`; `session.steer`
    /// and `session.interrupt` name the generation they act on. `nil` from any other server.
    public var executionGeneration: Int?

    public init(
        sessionID: String?,
        seq: Int? = nil,
        kind: Kind,
        offset: Int? = nil,
        usage: SessionUsage? = nil,
        executionGeneration: Int? = nil
    ) {
        self.sessionID = sessionID
        self.seq = seq
        self.kind = kind
        self.offset = offset
        self.usage = usage
        self.executionGeneration = executionGeneration
    }

    public enum Kind: Hashable, Sendable {
        case gatewayReady
        case messageStart(turnID: String?)
        /// `text == nil` marks a segment boundary.
        case messageDelta(text: String?, segment: Int?, turnID: String?)
        case messageInterim(text: String)
        case messageComplete(MessageCompletion)
        case reasoningDelta(text: String)
        case reasoningAvailable(text: String)
        /// Transient status line (spinner text). Empty string clears it. Never transcript content.
        case thinkingStatus(text: String)
        case toolGenerating(name: String)
        case toolStart(ToolStart)
        case toolProgress(toolID: String, message: String?, percent: Double?)
        case toolComplete(ToolCompletion)
        case statusUpdate(kind: String?, text: String?)
        /// `storedSessionID` is the payload's stored id; the event's `sessionID` stays the runtime id.
        case sessionTitle(storedSessionID: String?, title: String)
        /// `reasoningEffort`: the session's level (`""`/nil = provider default, `"none"` = thinking off); `fast`: speed tier;
        /// `turnStartedAt`: when the gateway says the running turn began (`turn_started_at`, only while `running`).
        case sessionInfo(
            model: String?, provider: String?, running: Bool?, reasoningEffort: String? = nil, fast: Bool? = nil,
            turnStartedAt: Date? = nil
        )
        case sessionsChanged
        /// `cron.changed`: the scheduled jobs changed on disk (an edit or a scheduler tick). A signal only; refetch.
        case cronChanged
        case error(message: String)
        /// A server request (approval/clarify) was withdrawn.
        case requestCancelled(requestID: String)
        /// `btw.complete` / `background.complete`: a side task finished.
        case sideComplete(SideCompletion)
        /// `session.control.update`: the goal state of the session changed.
        case sessionControl(SessionControl)
        case approvalCancelled(requestIDs: [String])
        /// Any `subagent.*` event of a `delegate_task` call: the agent's state after it (merged into its card by the board).
        case subagent(DelegateAgent)
        case unknown(type: String)

        /// Whether the event can add to or change the stored transcript. The ready, info, title, status, control and
        /// list-change signals only change chrome (a reconnect brings `session.info` again), so a cached copy of the
        /// chat stays valid through them.
        public var changesTranscript: Bool {
            switch self {
            case .gatewayReady, .sessionInfo, .sessionTitle, .sessionsChanged, .cronChanged, .statusUpdate, .thinkingStatus,
                 .sessionControl, .subagent, .unknown:
                false
            default:
                true
            }
        }
    }
}

public struct MessageCompletion: Hashable, Sendable {
    public enum Status: String, Hashable, Sendable {
        case complete, error, interrupted
    }

    public var text: String
    public var status: Status
    public var reasoning: String?
    public var errorMessage: String?
    public var finalAssistantRowID: Int?

    public init(text: String, status: Status, reasoning: String? = nil, errorMessage: String? = nil, finalAssistantRowID: Int? = nil) {
        self.text = text
        self.status = status
        self.reasoning = reasoning
        self.errorMessage = errorMessage
        self.finalAssistantRowID = finalAssistantRowID
    }
}

public struct ToolStart: Hashable, Sendable {
    public var toolID: String
    public var name: String
    /// Short human context (command, path, query…).
    public var context: String?
    public var args: JSONValue?

    public init(toolID: String, name: String, context: String? = nil, args: JSONValue? = nil) {
        self.toolID = toolID
        self.name = name
        self.context = context
        self.args = args
    }
}

public struct ToolCompletion: Hashable, Sendable {
    public var toolID: String
    public var name: String
    public var args: JSONValue?
    public var duration: TimeInterval?
    public var result: JSONValue?
    public var summary: String?
    /// What an edit changed, as the gateway renders it (`payload.inline_diff`: ANSI-coloured unified diff of `write_file`,
    /// `patch` and `skill_manage`); `nil` for any other tool and for an edit that changed nothing.
    public var inlineDiff: String?

    public init(
        toolID: String,
        name: String,
        args: JSONValue? = nil,
        duration: TimeInterval? = nil,
        result: JSONValue? = nil,
        summary: String? = nil,
        inlineDiff: String? = nil
    ) {
        self.toolID = toolID
        self.name = name
        self.args = args
        self.duration = duration
        self.result = result
        self.summary = summary
        self.inlineDiff = inlineDiff
    }
}

// MARK: - Server → client requests

public enum ApprovalChoice: String, Hashable, Sendable, CaseIterable {
    case once, session, always, deny
}

public struct ApprovalRequest: Hashable, Sendable {
    /// JSON-RPC id (`srq-…`) to answer.
    public var id: String
    public var sessionID: String?
    public var command: String
    public var description: String
    public var choices: [ApprovalChoice]
    public var toolName: String?
    /// The approval queue's own id (`params.request_id`); `approval.cancelled` events list these, not the `srq-…` id.
    public var approvalRequestID: String?

    public init(
        id: String,
        sessionID: String?,
        command: String,
        description: String,
        choices: [ApprovalChoice],
        toolName: String?,
        approvalRequestID: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.command = command
        self.description = description
        self.choices = choices
        self.toolName = toolName
        self.approvalRequestID = approvalRequestID
    }
}

public struct ClarifyQuestion: Hashable, Sendable, Identifiable {
    public var id: String
    public var question: String
    public var choices: [String]
    public var multiSelect: Bool

    public init(id: String, question: String, choices: [String], multiSelect: Bool) {
        self.id = id
        self.question = question
        self.choices = choices
        self.multiSelect = multiSelect
    }
}

public struct ClarifyRequest: Hashable, Sendable {
    public var id: String
    public var sessionID: String?
    public var questions: [ClarifyQuestion]

    public init(id: String, sessionID: String?, questions: [ClarifyQuestion]) {
        self.id = id
        self.sessionID = sessionID
        self.questions = questions
    }
}

/// Requests the server sends to the client. The gateway client answers unsupported methods itself.
public enum ServerRequest: Hashable, Sendable {
    case approval(ApprovalRequest)
    case clarify(ClarifyRequest)
    /// The open connection operation (`connection.request` / `connection.update` events, `pending_connection`).
    case connection(ConnectionRequest)
    case input(InputRequest)
    case other(OtherRequest)

    public var id: String {
        switch self {
        case let .approval(request): request.id
        case let .clarify(request): request.id
        case let .connection(request): request.id
        case let .input(request): request.id
        case let .other(request): request.id
        }
    }

    public var sessionID: String? {
        switch self {
        case let .approval(request): request.sessionID
        case let .clarify(request): request.sessionID
        case let .connection(request): request.sessionID
        case let .input(request): request.sessionID
        case let .other(request): request.sessionID
        }
    }

    /// Whether the server's own `session.active_list` status ("waiting") accounts for this request. A connection operation
    /// is an event, not a blocked server request: the server calls its session "working", so the app tracks the card itself
    /// (until the operation settles or its deadline passes).
    public var isReportedAsWaiting: Bool {
        if case .connection = self { return false }
        return true
    }

    /// The connection operation that settled with this frame: its card goes away.
    public var isSettledConnection: Bool {
        if case let .connection(operation) = self { return operation.isSettled }
        return false
    }

    /// Whether an `approval.cancelled` event (`queueIDs`, from runtime session `sessionID`) withdraws this request.
    /// Listed ids match the JSON-RPC `id` or the approval queue's own `approvalRequestID`. An empty list withdraws every
    /// approval of that session; an unknown (`nil`) event session or request session counts as a match, because the runtime
    /// id may not be adopted yet. Clarify requests are never withdrawn by an approval cancel.
    public func isWithdrawn(byQueueIDs queueIDs: [String], sessionID: String?) -> Bool {
        guard case let .approval(approval) = self else { return false }
        if queueIDs.isEmpty { return sessionID == nil || approval.sessionID == nil || approval.sessionID == sessionID }
        return queueIDs.contains(approval.id) || approval.approvalRequestID.map(queueIDs.contains) == true
    }
}

// MARK: - RPC results

public enum GatewayConnectionState: Hashable, Sendable {
    case disconnected
    case connecting
    case connected
    /// Lost the socket; retrying after `retryIn` seconds.
    case reconnecting(attempt: Int, retryIn: TimeInterval)
    /// Terminal: the server rejected authentication (ticket refused, HTTP 401/403, close code 4401/4403).
    /// The client stopped retrying; the app should re-authenticate or sign out. `start()` begins again.
    case failed(reason: String)
}

/// `session.create` / `session.resume` result.
public struct LiveSession: Hashable, Sendable {
    /// Runtime id: used for prompt.submit, interrupt, attachments, and matches event `sessionID`.
    public var runtimeID: String
    /// Stored id: used for REST (messages, pin, delete).
    public var storedID: String
    public var running: Bool
    public var model: String?
    public var provider: String?
    /// `session.info.reasoning_effort` as the server reported it (`""` = provider default).
    public var reasoningEffort: String?
    public var fast: Bool?
    /// Approval / clarify requests the server still waits on for this session (`open_requests` of `session.resume`).
    /// Authoritative after a (re)attach: replace any locally pending requests with this list.
    public var openRequests: [ServerRequest]
    /// Where the session runs and on which git branch (`info.cwd`, `info.branch`); `info.project` names the stored
    /// project that owns the folder, when there is one.
    public var cwd: String?
    public var branch: String?
    public var projectName: String?
    /// When the gateway says the running turn began (`turn_started_at`, epoch seconds; `nil` while idle, and on a server that
    /// does not send it). The one clock every timer of a running turn counts from, whoever started the turn.
    public var turnStartedAt: Date?

    public init(
        runtimeID: String,
        storedID: String,
        running: Bool,
        model: String?,
        provider: String? = nil,
        reasoningEffort: String? = nil,
        fast: Bool? = nil,
        openRequests: [ServerRequest] = [],
        cwd: String? = nil,
        branch: String? = nil,
        projectName: String? = nil,
        turnStartedAt: Date? = nil
    ) {
        self.runtimeID = runtimeID
        self.storedID = storedID
        self.running = running
        self.model = model
        self.provider = provider
        self.reasoningEffort = reasoningEffort
        self.fast = fast
        self.openRequests = openRequests
        self.cwd = cwd
        self.branch = branch
        self.projectName = projectName
        self.turnStartedAt = turnStartedAt
    }
}

public struct SubmitReceipt: Hashable, Sendable {
    public enum Status: String, Hashable, Sendable {
        case streaming, queued, steered
    }

    public var status: Status
    public var userRowID: Int?
    /// After a truncating submit: the row ids of the user turns that were kept (`nil` entries are gone).
    public var survivorUserRowIDs: [Int?]

    public init(status: Status, userRowID: Int?, survivorUserRowIDs: [Int?] = []) {
        self.status = status
        self.userRowID = userRowID
        self.survivorUserRowIDs = survivorUserRowIDs
    }
}

/// `image.attach_bytes` result: queued for the next `prompt.submit` of that session.
public struct AttachedImage: Hashable, Sendable {
    public var path: String
    public var name: String

    public init(path: String, name: String) {
        self.path = path
        self.name = name
    }
}

/// A picture in the agent's upload folder on the host.
public struct HostImage: Hashable, Sendable {
    public var path: String
    public var mime: String

    public init(path: String, mime: String) {
        self.path = path
        self.mime = mime
    }
}

/// `file.attach` result. Append `"\n\n" + refText` to the prompt text.
public struct AttachedFile: Hashable, Sendable {
    public var path: String
    public var name: String
    public var refText: String

    public init(path: String, name: String, refText: String) {
        self.path = path
        self.name = name
        self.refText = refText
    }
}

/// One session the gateway process holds live (`session.active_list`). `status` is the server's own word:
/// `idle`, `working`, `waiting` (blocked on an approval or clarify answer), `starting`, `streaming`, `resuming`.
public struct ActiveSession: Hashable, Sendable {
    public var runtimeID: String
    public var storedID: String
    public var status: String

    public init(runtimeID: String, storedID: String, status: String) {
        self.runtimeID = runtimeID
        self.storedID = storedID
        self.status = status
    }

    /// The session waits for the user's answer to an approval or clarify request.
    public var isAwaitingInput: Bool { status == "waiting" }

    /// A turn runs in the session (`working`, or `streaming` for a watched run). A session waiting for an answer is
    /// reported as `waiting` instead (see `isAwaitingInput`); `starting`, `resuming` and `idle` run no turn.
    public var isRunningTurn: Bool { status == "working" || status == "streaming" }
}

public enum GatewayError: Error, Equatable, Sendable {
    case notConnected
    case timeout(method: String)
    case rpc(code: Int, message: String)
    case decoding(String)
    case closed(code: Int?)
}

/// Realtime chat API for one account. One WebSocket shared by the whole app; reconnects automatically
/// (exponential backoff 1·2ⁿ s with jitter, capped at 30 s; fresh ticket each attempt).
public protocol GatewayServicing: Sendable, ChatControlServicing, SideTurnServicing, SubagentServicing {
    func start() async
    func stop() async
    /// The network probably changed (app foregrounded, path update). Connected: pings now and reconnects at once when
    /// the socket does not answer within seconds. Backing off: retries without waiting out the delay. Not started: no-op.
    func reconnectNow() async
    /// Current and future connection states (replays the current state first). Each call is an independent subscriber.
    func connectionStates() -> AsyncStream<GatewayConnectionState>
    /// Every event notification, for every session. Each call is an independent subscriber.
    func events() -> AsyncStream<GatewayEvent>
    /// Approval / clarify requests. Each call is an independent subscriber.
    func serverRequests() -> AsyncStream<ServerRequest>

    func createSession(profile: String?, title: String?, hidden: Bool, overrides: SessionOverrides) async throws -> LiveSession
    /// Attaches this socket to a stored session so its events arrive. Safe to call again after reconnect.
    func resumeSession(storedID: String, profile: String?) async throws -> LiveSession
    /// `prompt.submit`; `origin` marks a spoken turn (`voice_turn`, `interrupted`) or a GPT-Live delegation. `submissionID`
    /// names this one message: a server with session authority admits input by it (an answer to a repeated id is the
    /// first one's receipt, not a second turn), so every attempt to send the same message carries the same id.
    func submit(runtimeID: String, text: String, origin: PromptOrigin, submissionID: String) async throws -> SubmitReceipt
    func interrupt(runtimeID: String) async throws
    /// `session.active_list`: every session the server holds live, whichever client started it. The only way to learn
    /// that a session this socket is not attached to waits for an answer.
    func activeSessions() async throws -> [ActiveSession]
    func attachImage(runtimeID: String, data: Data, filename: String) async throws -> AttachedImage
    /// A picture already in the upload folder (`DashboardServicing.uploadImage`) goes with the session's next submit.
    func attachUploadedImage(runtimeID: String, path: String, mime: String) async throws
    func detachImage(runtimeID: String, path: String) async throws
    func attachFile(runtimeID: String, data: Data, mimeType: String, filename: String) async throws -> AttachedFile

    func answer(_ request: ApprovalRequest, choice: ApprovalChoice) async throws
    /// `answers == nil` cancels the clarify request.
    func answer(_ request: ClarifyRequest, answers: [String: String]?) async throws
    /// `connection.respond`: approve or skip rows of an open connection operation, or end it.
    func answer(_ request: ConnectionRequest, with answer: ConnectionAnswer) async throws
    /// A masked or typed input (`secret`, `sudo`, `vault.*`): the value; `""` skips.
    func answer(_ request: InputRequest, value: String) async throws
    /// Any other request: `value` answers it in its own words, `nil` declines (the picker's cancel, a skipped beat).
    func answer(_ request: OtherRequest, value: String?) async throws

    func listBots() async throws -> [BotProfile]
    /// Avatar image bytes, `nil` when the profile has none.
    func botAvatar(profile: String) async throws -> Data?

    // MARK: Agents (profiles)

    /// `profiles.describe`: instructions, pinned model, skills, toolsets and MCP servers of one profile.
    func describeProfile(name: String) async throws -> ProfileDescription
    /// `profiles.configure`: applies any subset of the profile's sections; read `applied`, sections fail independently.
    func configureProfile(name: String, changes: ProfileChanges) async throws -> ProfileConfigureResult
    /// `profiles.create`.
    func createProfile(_ profile: NewProfile) async throws -> ProfileCreation
    /// `profiles.set_asset` (avatar): PNG, JPEG or WebP up to 2 MB.
    func setProfileAvatar(name: String, imageData: Data, mimeType: String) async throws
    /// `profiles.set_asset` with `clear`: removes the avatar.
    func clearProfileAvatar(name: String) async throws
    /// `config.get reasoning` scoped to the profile: the default reasoning level of its new chats.
    func profileReasoning(name: String) async throws -> ReasoningEffort
    /// `config.set reasoning` (global scope) scoped to the profile.
    func setProfileReasoning(name: String, effort: ReasoningEffort) async throws

    // MARK: Per-chat model settings (session scoped)

    /// Switches the chat's model: the revision-fenced `session.mutate` operation `model` (`config.set model` on a server
    /// that predates it). A busy session answers `.applied(deferred: true)`: the pick lands at the next turn.
    /// A guarded target answers `.confirmationRequired` until `confirmExpensive` is sent. A refusal of the server's
    /// session authority throws `SessionMutationRefusal`.
    func setSessionModel(
        runtimeID: String, provider: String, model: String, confirmExpensive: Bool
    ) async throws -> ModelSwitchResult
    func setSessionReasoning(runtimeID: String, effort: ReasoningEffort) async throws
    func setSessionFast(runtimeID: String, enabled: Bool) async throws
}

extension GatewayServicing {
    /// A chat that starts with the profile's own model, reasoning level and speed.
    public func createSession(profile: String?, title: String?, hidden: Bool) async throws -> LiveSession {
        try await createSession(profile: profile, title: title, hidden: hidden, overrides: .none)
    }

    /// A typed message under a fresh submission id.
    public func submit(runtimeID: String, text: String) async throws -> SubmitReceipt {
        try await submit(runtimeID: runtimeID, text: text, origin: .typed)
    }

    /// A message sent once, under a fresh submission id. A resend of the same message passes its own id instead.
    public func submit(runtimeID: String, text: String, origin: PromptOrigin) async throws -> SubmitReceipt {
        try await submit(runtimeID: runtimeID, text: text, origin: origin, submissionID: SubmissionID.make())
    }
}

/// The identity of one outgoing message (`prompt.submit` `submission_id`): a lower-case UUID, as Hermes Desktop mints it.
public enum SubmissionID {
    public static func make() -> String { UUID().uuidString.lowercased() }
}
