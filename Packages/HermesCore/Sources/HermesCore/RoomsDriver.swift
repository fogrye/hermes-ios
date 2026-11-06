import Foundation

// `groups.state`: what the room's driver is doing right now (who works, what waits on the user) next to the room itself.

/// A live task of one member (`member_activity`).
public struct RoomMemberActivity: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case queued
        case running
        case stopping
        case other(String)

        init(wire: String) {
            switch wire {
            case "queued": self = .queued
            case "running": self = .running
            case "stopping": self = .stopping
            default: self = .other(wire)
            }
        }
    }

    public var memberID: String
    public var status: Status
    public var threadID: String?
    /// 0-based round of the discussion the task works in.
    public var roundIndex: Int?
    public var startedAt: Date?
    /// The tool the member is in right now (only the process running the turn knows).
    public var tool: String?
    /// The member's last sign of life.
    public var progressAt: Date?

    public init(
        memberID: String,
        status: Status,
        threadID: String? = nil,
        roundIndex: Int? = nil,
        startedAt: Date? = nil,
        tool: String? = nil,
        progressAt: Date? = nil
    ) {
        self.memberID = memberID
        self.status = status
        self.threadID = threadID
        self.roundIndex = roundIndex
        self.startedAt = startedAt
        self.tool = tool
        self.progressAt = progressAt
    }

    init?(json: JSONValue) {
        guard let memberID = json.roomText("member_id") else { return nil }
        self.init(
            memberID: memberID,
            status: Status(wire: json["status"]?.stringValue ?? ""),
            threadID: json.roomText("thread_id"),
            roundIndex: json["round_index"]?.intValue,
            startedAt: json.roomDate("started_at"),
            tool: json.roomText("tool"),
            progressAt: json.roomDate("progress_at")
        )
    }

    /// Working on a turn now (not just waiting its turn).
    public var isRunning: Bool { status == .running || status == .stopping }
}

/// What the user may answer on a command approval a member's tool raised.
public enum RoomApprovalChoice: String, Hashable, Sendable {
    case once
    case deny
}

/// The command a member asks to run (`pending_actions[].approval`).
public struct RoomApprovalPrompt: Hashable, Sendable {
    public var command: String
    public var description: String
    /// The choices the gateway offers for this exact request.
    public var choices: [RoomApprovalChoice]
    public var requestID: String?
    /// Seconds the gateway waits for the answer.
    public var timeout: Int?

    public init(
        command: String = "",
        description: String = "",
        choices: [RoomApprovalChoice] = [],
        requestID: String? = nil,
        timeout: Int? = nil
    ) {
        self.command = command
        self.description = description
        self.choices = choices
        self.requestID = requestID
        self.timeout = timeout
    }

    init(json: JSONValue) {
        self.init(
            command: json["command"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            description: json["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            choices: (json["choices"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(RoomApprovalChoice.init(rawValue:)) },
            requestID: json.roomText("request_id") ?? json.roomText("prompt_id"),
            timeout: json["timeout_s"]?.intValue
        )
    }
}

/// Something the room waits on: an approval of a member's command, or a stalled attempt that can be retried.
public struct RoomPendingAction: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case approval
        case retry
        case discard
        case other(String)

        init(wire: String) {
            switch wire {
            case "approval": self = .approval
            case "retry": self = .retry
            case "discard": self = .discard
            default: self = .other(wire)
            }
        }
    }

    public var kind: Kind
    public var memberID: String
    public var taskID: String
    public var executionGeneration: Int?
    /// The id an approval answer must carry.
    public var requestID: String?
    public var approval: RoomApprovalPrompt?

    public var id: String { "\(taskID)#\(executionGeneration ?? 0)#\(requestID ?? "")" }

    public init(
        kind: Kind,
        memberID: String,
        taskID: String,
        executionGeneration: Int? = nil,
        requestID: String? = nil,
        approval: RoomApprovalPrompt? = nil
    ) {
        self.kind = kind
        self.memberID = memberID
        self.taskID = taskID
        self.executionGeneration = executionGeneration
        self.requestID = requestID
        self.approval = approval
    }

    init?(json: JSONValue) {
        guard let taskID = json.roomText("task_id") else { return nil }
        self.init(
            kind: Kind(wire: json["kind"]?.stringValue ?? ""),
            memberID: json["member_id"]?.stringValue ?? "",
            taskID: taskID,
            executionGeneration: json["execution_generation"]?.intValue,
            requestID: json.roomText("request_id"),
            approval: json["approval"].flatMap { $0.isNull ? nil : RoomApprovalPrompt(json: $0) }
        )
    }

    /// Allow once is offered only for the exact pending request and only when it shows what would run: a command, or
    /// for a synthetic tool label (`<tool> (…)`, which names no command) the description of the operation. A
    /// description with no command, or a label with no description, authorizes nothing (Desktop's rule).
    public var allowsApprovingOnce: Bool {
        guard kind == .approval, let approval, let requestID, !requestID.isEmpty,
              approval.requestID == nil || approval.requestID == requestID,
              approval.choices.contains(.once)
        else { return false }
        if approval.command.isEmpty { return false }
        let labelled = approval.command.hasPrefix("<") && approval.command.contains("> (")
        return !labelled || !approval.description.isEmpty
    }

    /// Denying needs only the exact request.
    public var allowsDenying: Bool {
        guard kind == .approval, let requestID, !requestID.isEmpty else { return false }
        return approval?.choices.contains(.deny) ?? true
    }
}

/// `driver_status` of `groups.state`.
public struct RoomDriverStatus: Hashable, Sendable {
    /// The driver process is up.
    public var running: Bool
    /// Some member works or is queued.
    public var working: Bool
    public var blocked: Bool
    /// Tasks by outcome: `running`, `settled`, `failed`, `cancelled`, `stopping`, …
    public var counts: [String: Int]
    public var pendingActions: [RoomPendingAction]
    public var memberActivity: [RoomMemberActivity]
    /// The last failure to prepare the room's members, `nil` once one succeeds.
    public var lastError: String?
    public var maxRounds: Int?
    public var maxContinues: Int?

    public init(
        running: Bool = true,
        working: Bool = false,
        blocked: Bool = false,
        counts: [String: Int] = [:],
        pendingActions: [RoomPendingAction] = [],
        memberActivity: [RoomMemberActivity] = [],
        lastError: String? = nil,
        maxRounds: Int? = nil,
        maxContinues: Int? = nil
    ) {
        self.running = running
        self.working = working
        self.blocked = blocked
        self.counts = counts
        self.pendingActions = pendingActions
        self.memberActivity = memberActivity
        self.lastError = lastError
        self.maxRounds = maxRounds
        self.maxContinues = maxContinues
    }

    public init(json: JSONValue) {
        var counts: [String: Int] = [:]
        for (key, value) in json["counts"]?.objectValue ?? [:] {
            if let number = value.intValue { counts[key] = number }
        }
        self.init(
            running: json["running"]?.boolValue ?? false,
            working: json["working"]?.boolValue ?? false,
            blocked: json["blocked"]?.boolValue ?? false,
            counts: counts,
            pendingActions: (json["pending_actions"]?.arrayValue ?? []).compactMap(RoomPendingAction.init(json:)),
            memberActivity: (json["member_activity"]?.arrayValue ?? []).compactMap(RoomMemberActivity.init(json:)),
            lastError: json.roomText("last_error"),
            maxRounds: json["max_rounds"]?.intValue,
            maxContinues: json["max_continues"]?.intValue
        )
    }

    /// Stop can do something: a task runs or waits.
    public var isActive: Bool { working || !memberActivity.isEmpty }

    /// Approvals the user has to answer.
    public var approvals: [RoomPendingAction] { pendingActions.filter { $0.kind == .approval } }

    /// Stalled attempts the user may retry.
    public var retries: [RoomPendingAction] { pendingActions.filter { $0.kind == .retry } }

    /// A Stop is settling its tasks (the gateway calls the room blocked meanwhile).
    public var isStopping: Bool { (counts["stopping"] ?? 0) > 0 || memberActivity.contains { $0.status == .stopping } }
}

/// `groups.state`: the room, its driver and its context. The driver is `nil` when the gateway's driver is down.
public struct RoomState: Hashable, Sendable {
    public var room: HostedRoom
    public var driver: RoomDriverStatus?
    public var context: RoomContext?

    public init(room: HostedRoom, driver: RoomDriverStatus? = nil, context: RoomContext? = nil) {
        self.room = room
        self.driver = driver
        self.context = context
    }

    public init?(json: JSONValue) {
        guard let room = json["room"].flatMap(HostedRoom.init(json:)) else { return nil }
        self.init(
            room: room,
            driver: json["driver_status"].flatMap { $0.isNull ? nil : RoomDriverStatus(json: $0) },
            context: json["context"].flatMap { $0.isNull ? nil : RoomContext(json: $0) }
        )
    }
}
