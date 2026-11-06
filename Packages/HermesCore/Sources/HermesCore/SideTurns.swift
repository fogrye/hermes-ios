import Foundation

// Side turns (`/btw`, `/bg`) and the session goal (`/goal`): the models of `prompt.btw`, `prompt.background`,
// `session.control(.read)` and their events. Hermes 0.22.7, `tui_gateway/methods_prompt.py` and
// `methods_session_control.py`.

/// A turn that runs beside the main conversation and answers with its own event.
public enum SideTaskKind: String, Hashable, Sendable {
    /// `/btw`: a side question over a snapshot of the conversation (no tools, nothing stored). Answer: `btw.complete`.
    case aside
    /// `/bg`: a prompt on a fresh agent with its own session. Answer: `background.complete`.
    case background
}

/// `btw.complete` / `background.complete`: the finished side task. A failed one carries `error: <reason>` as its text.
public struct SideCompletion: Hashable, Sendable {
    public var kind: SideTaskKind
    public var taskID: String
    /// `btw.complete` echoes the question.
    public var question: String?
    public var text: String

    public init(kind: SideTaskKind, taskID: String, question: String? = nil, text: String) {
        self.kind = kind
        self.taskID = taskID
        self.question = question
        self.text = text
    }

    /// The server reports a failed side agent as the text `error: <exception>`.
    public var failure: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("error:") else { return nil }
        let reason = trimmed.dropFirst("error:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return reason.isEmpty ? "The task failed." : reason
    }
}

/// The session's standing goal as `session.control.read` reports it (`GoalSnapshot`, a frontend-safe subset of the
/// server's `GoalState`).
public struct SessionGoal: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case active, paused, done
        /// A status word this app does not know.
        case other(String)

        init(word: String) {
            switch word {
            case "active": self = .active
            case "paused": self = .paused
            case "done": self = .done
            default: self = .other(word)
            }
        }
    }

    public var title: String
    public var status: Status
    public var turnsUsed: Int
    public var maxTurns: Int
    public var subgoals: [String]
    /// The quality-gate commands the goal waits on.
    public var gateCommands: [String]
    /// The judge's last verdict (`done`, `blocked`, `continue`, `wait`, `skipped`) and its one-line reason.
    public var lastVerdict: String?
    public var lastReason: String?
    /// Why the goal paused by itself (turn budget, judged unachievable).
    public var pausedReason: String?
    /// What the goal waits on, when parked (`until`, a session or a process).
    public var waitReason: String?
    /// The contract's outcome line, when the goal has one.
    public var outcome: String?

    public init(
        title: String,
        status: Status,
        turnsUsed: Int = 0,
        maxTurns: Int = 0,
        subgoals: [String] = [],
        gateCommands: [String] = [],
        lastVerdict: String? = nil,
        lastReason: String? = nil,
        pausedReason: String? = nil,
        waitReason: String? = nil,
        outcome: String? = nil
    ) {
        self.title = title
        self.status = status
        self.turnsUsed = turnsUsed
        self.maxTurns = maxTurns
        self.subgoals = subgoals
        self.gateCommands = gateCommands
        self.lastVerdict = lastVerdict
        self.lastReason = lastReason
        self.pausedReason = pausedReason
        self.waitReason = waitReason
        self.outcome = outcome
    }

    /// `nil` when the snapshot has no goal (`null`) or the title is empty.
    public init?(json: JSONValue?) {
        guard let json, json.objectValue != nil, let title = json["title"]?.stringValue,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let outcome = json["contract"]?["outcome"]?.stringValue
        let wait = json["wait_barrier"]
        self.init(
            title: title,
            status: Status(word: json["status"]?.stringValue ?? "active"),
            turnsUsed: json["turns_used"]?.intValue ?? 0,
            maxTurns: json["max_turns"]?.intValue ?? 0,
            subgoals: (json["subgoals"]?.arrayValue ?? []).compactMap(\.stringValue),
            gateCommands: (json["gates"]?.arrayValue ?? []).compactMap { $0["command"]?.stringValue },
            lastVerdict: json["last_verdict"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            lastReason: json["last_reason"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            pausedReason: json["paused_reason"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            waitReason: wait?["reason"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            outcome: outcome.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    public var isActive: Bool { status == .active }
    public var isParked: Bool { isActive && waitReason != nil }
}

/// `session.control.read` / the `session.control.update` event: the persisted automation state of a session. Only the
/// goal is used here (loops and heartbeats are not part of the phone's scope).
public struct SessionControl: Hashable, Sendable {
    public var goal: SessionGoal?
    public var revision: String

    public init(goal: SessionGoal?, revision: String = "") {
        self.goal = goal
        self.revision = revision
    }

    /// Decodes `{control: {goal, revision, …}}` (the RPC result and the event payload) or the bare snapshot.
    public init(json: JSONValue) {
        let snapshot = json["control"] ?? json
        self.init(goal: SessionGoal(json: snapshot["goal"]), revision: snapshot["revision"]?.stringValue ?? "")
    }
}

/// The goal actions `session.control` accepts.
public enum GoalAction: String, Hashable, Sendable {
    case pause = "goal.pause"
    case resume = "goal.resume"
    case clear = "goal.clear"
}

/// `session.control`'s answer: the resulting snapshot and what the command printed.
public struct ControlActionResult: Hashable, Sendable {
    public var control: SessionControl
    /// A turn the action asks the client to send (`/goal resume` hands back the continuation prompt).
    public var message: String?
    /// What the command said ("▶ Goal resumed: …").
    public var notice: String?

    public init(control: SessionControl, message: String? = nil, notice: String? = nil) {
        self.control = control
        self.message = message
        self.notice = notice
    }

    public init(json: JSONValue) {
        let dispatch = json["dispatch"]
        func text(_ key: String) -> String? {
            dispatch?[key]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        self.init(
            control: SessionControl(json: json),
            message: text("message"),
            notice: text("notice") ?? text("output")
        )
    }
}

/// The side-turn and goal calls of the gateway.
public protocol SideTurnServicing: Sendable {
    /// `prompt.btw`: asks `text` over a snapshot of the conversation without interrupting it. Returns the task id; the
    /// answer arrives as `btw.complete`.
    func askAside(runtimeID: String, text: String) async throws -> String
    /// `prompt.background`: runs `text` on a fresh agent. Returns the task id; the result arrives as `background.complete`.
    func runInBackground(runtimeID: String, text: String) async throws -> String
    /// `session.control.read`.
    func sessionControl(runtimeID: String) async throws -> SessionControl
    /// `session.control` with a goal action.
    func controlGoal(runtimeID: String, action: GoalAction) async throws -> ControlActionResult
}
