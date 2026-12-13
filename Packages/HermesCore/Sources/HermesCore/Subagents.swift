import Foundation

// Hermes' delegate agents ("subagents"): the `subagent.*` gateway events a `delegate_task` call produces, the card state
// they fold into, and the control calls. Ported from the old app's `DelegateAgentActivity`, with one card per delegation.

/// One delegate agent as the transcript card shows it.
public struct DelegateAgent: Identifiable, Hashable, Sendable {
    public enum Status: String, Hashable, Sendable {
        case queued, running, completed, failed, interrupted

        public var isActive: Bool { self == .queued || self == .running }
    }

    public struct Line: Identifiable, Hashable, Sendable {
        public enum Kind: String, Hashable, Sendable { case progress, summary, thinking, tool }

        public var id: Int
        public var kind: Kind
        public var text: String
        public var isError: Bool

        public init(id: Int = 0, kind: Kind, text: String, isError: Bool = false) {
            self.id = id
            self.kind = kind
            self.text = text
            self.isError = isError
        }
    }

    /// Most stream lines an agent keeps.
    public static let streamLimit = 20

    /// Hermes' `subagent_id`; without one (older emitters) the delegation id and slot, or the goal, name the agent.
    public var id: String
    public var goal: String
    public var model: String?
    public var status: Status
    /// Agents in this agent's delegation, and this one's slot (0-based).
    public var taskCount: Int
    public var taskIndex: Int
    /// Hermes' `delegation_id`; arrives with a later event than the first on some emitters.
    public var delegationID: String?
    /// The tool the agent runs now (mono line two while running).
    public var currentTool: String?
    public var summary: String?
    /// Why a failed agent failed: `failure_reason` when the emitter sends it (the gateway drops it today), else the
    /// `summary` of a `failed` / `error` completion (Hermes puts the error text there), "Timed out after N s" for `timeout`.
    public var failureReason: String?
    public var stream: [Line]
    /// True when `id` is Hermes' own `subagent_id`, so `subagent.list` can confirm the agent still runs.
    public var hasGatewayID: Bool
    /// The first event this client saw for the agent (the timer starts here), and the one that ended it.
    public var startedAt: Date?
    public var finishedAt: Date?
    /// Which card the agent belongs to (see `SubagentBoard`).
    public var groupKey: String

    public init(
        id: String,
        goal: String = "",
        model: String? = nil,
        status: Status = .queued,
        taskCount: Int = 1,
        taskIndex: Int = 0,
        delegationID: String? = nil,
        currentTool: String? = nil,
        summary: String? = nil,
        failureReason: String? = nil,
        stream: [Line] = [],
        hasGatewayID: Bool = false,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        groupKey: String = ""
    ) {
        self.id = id
        self.goal = goal
        self.model = model
        self.status = status
        self.taskCount = taskCount
        self.taskIndex = taskIndex
        self.delegationID = delegationID
        self.currentTool = currentTool
        self.summary = summary
        self.failureReason = failureReason
        self.stream = stream
        self.hasGatewayID = hasGatewayID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.groupKey = groupKey
    }

    /// Steer and Stop exist only for an agent that is still alive and that Hermes knows by its own id.
    public var isSteerable: Bool { status.isActive && hasGatewayID }

    /// Folds a later event for the same agent in: blank fields keep what earlier events said, a finished agent stays
    /// finished (a late progress event carries no status), and a running one is not sent back to the queue.
    public func merged(with update: Self, at date: Date) -> Self {
        var merged = update
        if merged.goal.isEmpty { merged.goal = goal }
        merged.model = update.model ?? model
        if !status.isActive { merged.status = status }
        if status == .running, update.status == .queued { merged.status = .running }
        merged.currentTool = merged.status.isActive ? update.currentTool ?? currentTool : nil
        merged.summary = update.summary ?? summary
        merged.failureReason = update.failureReason ?? failureReason
        merged.delegationID = update.delegationID ?? delegationID
        merged.hasGatewayID = hasGatewayID || update.hasGatewayID
        merged.groupKey = groupKey
        merged.taskCount = max(taskCount, update.taskCount)
        merged.startedAt = startedAt ?? date
        merged.finishedAt = finishedAt ?? (merged.status.isActive ? nil : date)
        // The ids of lines are positions in the agent's whole history, so they stay unique through the cap.
        let next = stream.last.map { $0.id + 1 } ?? 0
        let added = update.stream.enumerated().map { offset, line in
            Line(id: next + offset, kind: line.kind, text: line.text, isError: line.isError)
        }
        merged.stream = Array((stream + added).suffix(Self.streamLimit))
        return merged
    }

    /// The `subagent.*` frame as an update (`type` is the full event name). `nil` when the frame has no payload.
    public static func update(fromEvent type: String, payload: JSONValue, sessionID: String?) -> Self {
        func nonEmpty(_ key: String) -> String? { payload[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        let subagentID = nonEmpty("subagent_id")
        let goal = payload["goal"]?.stringValue ?? payload["task"]?.stringValue ?? ""
        let taskIndex = payload["task_index"]?.intValue ?? 0
        let delegationID = nonEmpty("delegation_id")
        let session = sessionID ?? ""
        // The id fallback chain: `subagent_id`, `id` / `agent_id`, delegation id + slot, session + slot + goal.
        let id = subagentID ?? nonEmpty("id") ?? nonEmpty("agent_id")
            ?? delegationID.map { "\(session)/\($0)#\(taskIndex)" } ?? "\(session)/#\(taskIndex):\(goal)"
        let wire = payload["status"]?.stringValue?.lowercased()
        let status: Status
        switch wire {
        case "queued": status = .queued
        case "running": status = .running
        case "completed": status = .completed
        case "interrupted": status = .interrupted
        case "failed", "error", "timeout": status = .failed
        default:
            // No usable status: the event's name says (older emitters).
            if type.contains("fail") {
                status = .failed
            } else if type.contains("interrupt") {
                status = .interrupted
            } else if type.contains("complete") || type.contains("finish") {
                status = .completed
            } else {
                status = type.contains("spawn") ? .queued : .running
            }
        }
        let text = payload["text"]?.stringValue ?? payload["message"]?.stringValue ?? payload["summary"]?.stringValue ?? ""
        let kind: Line.Kind = if type.contains("tool") {
            .tool
        } else if type.contains("thinking") {
            .thinking
        } else {
            type.contains("progress") ? .progress : .summary
        }
        let summary = nonEmpty("summary")
        // A tool event's `text` is only the call's preview; the line keeps the tool's name in front of it.
        let lineText = kind == .tool
            ? [nonEmpty("tool_name") ?? nonEmpty("tool"), text.isEmpty ? nil : text].compactMap { $0 }.joined(separator: " ") : text
        var reason: String?
        if status == .failed {
            if wire == "timeout" {
                let seconds = payload["duration_seconds"]?.doubleValue.map { Int($0.rounded()) }
                reason = nonEmpty("failure_reason") ?? seconds.map { "Timed out after \($0) s" } ?? "Timed out"
            } else {
                reason = nonEmpty("failure_reason") ?? summary ?? (text.isEmpty ? nil : text)
            }
        }
        return Self(
            id: id, goal: goal, model: nonEmpty("model"), status: status,
            taskCount: max(1, payload["task_count"]?.intValue ?? 1), taskIndex: taskIndex, delegationID: delegationID,
            currentTool: nonEmpty("tool_name") ?? nonEmpty("tool") ?? nonEmpty("current_tool"),
            summary: summary, failureReason: reason,
            stream: lineText.isEmpty ? [] : [Line(kind: kind, text: lineText, isError: status == .failed)],
            hasGatewayID: subagentID != nil
        )
    }
}

/// One delegation's card: its agents in slot order, padded with queued placeholders up to `taskCount` so the card has its
/// final height from the first frame.
public struct SubagentGroup: Identifiable, Hashable, Sendable {
    public var id: String
    public var agents: [DelegateAgent]
    /// The transcript item the card sits under; `nil` = the start of the transcript.
    public var afterItemID: String?

    public init(id: String, agents: [DelegateAgent], afterItemID: String?) {
        self.id = id
        self.agents = agents
        self.afterItemID = afterItemID
    }

    public var count: Int { agents.count }
    public var activeCount: Int { agents.count { $0.status.isActive } }
    public var settledCount: Int { count - activeCount }
    public var failedCount: Int { agents.count { $0.status == .failed } }
    public var allCompleted: Bool { !agents.isEmpty && agents.allSatisfy { $0.status == .completed } }

    public enum Phase: String, Hashable, Sendable {
        /// An agent still queued or running: the card is open.
        case live
        /// Everything completed: the card folds to one row.
        case folded
        /// Settled with a failed or stopped agent: the card stays open.
        case needsLook
    }

    public var phase: Phase { activeCount > 0 ? .live : allCompleted ? .folded : .needsLook }

    /// The first start to the last end ("2m 06s" in the header); live: to `now`.
    public func elapsed(now: Date) -> TimeInterval {
        guard let start = agents.compactMap(\.startedAt).min() else { return 0 }
        let end = activeCount > 0 ? now : agents.compactMap(\.finishedAt).max() ?? now
        return max(0, end.timeIntervalSince(start))
    }
}

/// The delegate agents of a chat and the reduction of their events. Pure value type.
///
/// Agents are kept flat, in first-seen order, each with a `groupKey`: its delegation id, or (while an emitter has not sent one
/// yet) a key of the open batch of the same size that has a free slot. When a later event names the delegation, every agent of
/// the provisional key moves to it. Settled agents stay for as long as the board lives (the chat stays open); it is empty
/// again for a chat that is opened anew.
public struct SubagentBoard: Sendable, Equatable {
    public private(set) var agents: [DelegateAgent] = []
    private var anchors: [String: String] = [:]
    private var order: [String] = []
    private var provisional = 0
    private var delegationKeys: [String: String] = [:]

    public init() {}

    public var isEmpty: Bool { agents.isEmpty }
    public var activeCount: Int { agents.count { $0.status.isActive } }
    /// The first start among the agents that still run (the waiting line's timer when no turn runs).
    public var oldestActiveStart: Date? { agents.filter { $0.status.isActive }.compactMap(\.startedAt).min() }

    /// Folds one `subagent.*` update in. `afterItemID`: the transcript's newest item, where a new card is anchored.
    public mutating func apply(_ update: DelegateAgent, afterItemID: String?, at date: Date) {
        let known = update.delegationID.flatMap { delegationKeys[$0] }
        if let index = agents.firstIndex(where: { $0.id == update.id }) {
            var merged = agents[index].merged(with: update, at: date)
            if let delegation = update.delegationID {
                // A card keeps the key it was first drawn with, so its row is never rebuilt when the delegation id arrives.
                if let known {
                    if known != merged.groupKey {
                        move(from: merged.groupKey, to: known)
                        merged.groupKey = known
                    }
                } else {
                    delegationKeys[delegation] = merged.groupKey
                }
            }
            agents[index] = merged
            return
        }
        var agent = update
        agent.startedAt = date
        if !agent.status.isActive { agent.finishedAt = date }
        agent.groupKey = known ?? update.delegationID ?? openBatch(for: update) ?? newBatch()
        if let delegation = update.delegationID, known == nil { delegationKeys[delegation] = agent.groupKey }
        if !order.contains(agent.groupKey) {
            anchors[agent.groupKey] = afterItemID
            order.append(agent.groupKey)
        }
        agents.append(agent)
    }

    /// The cards, in the order they appeared.
    public var groups: [SubagentGroup] {
        order.compactMap { key in
            let members = agents.filter { $0.groupKey == key }
            guard !members.isEmpty else { return nil }
            let count = max(members.map(\.taskCount).max() ?? 1, members.count)
            var slots: [DelegateAgent?] = Array(repeating: nil, count: count)
            var overflow: [DelegateAgent] = []
            for member in members {
                if member.taskIndex >= 0, member.taskIndex < count, slots[member.taskIndex] == nil {
                    slots[member.taskIndex] = member
                } else {
                    overflow.append(member)
                }
            }
            var spare = overflow[...]
            let filled = slots.enumerated().map { index, slot in
                slot ?? spare.popFirst() ?? DelegateAgent(
                    id: "\(key)#slot\(index)", status: .queued, taskCount: count, taskIndex: index, groupKey: key
                )
            }
            return SubagentGroup(id: key, agents: filled, afterItemID: anchors[key])
        }
    }

    private mutating func newBatch() -> String {
        provisional += 1
        return "batch-\(provisional)"
    }

    /// The newest provisional batch of the same size with a free slot for `update`.
    private func openBatch(for update: DelegateAgent) -> String? {
        order.last { key in
            guard key.hasPrefix("batch-") else { return false }
            let members = agents.filter { $0.groupKey == key }
            return members.contains { $0.taskCount == update.taskCount }
                && !members.contains { $0.taskIndex == update.taskIndex } && members.count < update.taskCount
        }
    }

    /// Two provisional cards turned out to be one delegation: the agents of `old` join `new`.
    private mutating func move(from old: String, to new: String) {
        for index in agents.indices where agents[index].groupKey == old { agents[index].groupKey = new }
        order.removeAll { $0 == old }
        anchors[old] = nil
    }
}

/// The control calls of the gateway for delegate agents (`subagent.steer`, `subagent.interrupt`).
public protocol SubagentServicing: Sendable {
    /// Queues `text` into one running agent; it takes it at its next tool step. False when Hermes rejected it (the agent is
    /// not running for this session).
    func steerSubagent(runtimeID: String, subagentID: String, text: String) async throws -> Bool
    /// Stops one running agent. False when Hermes no longer has that agent running for this session.
    func interruptSubagent(runtimeID: String, subagentID: String) async throws -> Bool
}
