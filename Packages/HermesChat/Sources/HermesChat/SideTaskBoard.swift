import Foundation
import HermesCore

/// One side question (`/btw`) or background run (`/bg`): a card beside the main conversation, never part of its turn.
public struct SideTask: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case running
        case done
        case failed(String)
    }

    /// Local, stable identity (the server's task id arrives with the RPC answer, or even after the event).
    public var id: String
    /// The server's id, once known.
    public var taskID: String?
    public var kind: SideTaskKind
    /// The question (`/btw`) or the prompt (`/bg`).
    public var prompt: String
    public var status: Status
    /// The answer (`done`).
    public var text: String
    /// The transcript item the card sits under; `nil` = the start of the transcript.
    public var afterItemID: String?
    public var startedAt: Date
    public var finishedAt: Date?

    public init(
        id: String,
        taskID: String? = nil,
        kind: SideTaskKind,
        prompt: String,
        status: Status = .running,
        text: String = "",
        afterItemID: String?,
        startedAt: Date,
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.kind = kind
        self.prompt = prompt
        self.status = status
        self.text = text
        self.afterItemID = afterItemID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    public var isRunning: Bool { status == .running }
}

/// The side tasks of a chat and the reduction of their events. Pure value type.
///
/// A task is created when the user asks (so its card shows at once), learns its server id from the RPC answer, and is
/// finished by `btw.complete` / `background.complete`. The event may outrun the answer, and a task another client of the
/// same session started has no card at all: both are handled (the first is held until its answer, the second gets a
/// card of its own). A task the user stopped waiting for is ignored when its result arrives.
public struct SideTaskBoard: Sendable, Equatable {
    public private(set) var tasks: [SideTask] = []
    /// Completions that arrived before any task claimed their id.
    private var unclaimed: [String: SideCompletion] = [:]
    /// Server ids of tasks nobody waits for any more.
    private var ignored: Set<String> = []

    public init() {}

    public var running: [SideTask] { tasks.filter(\.isRunning) }
    public var runningCount: Int { tasks.reduce(0) { $0 + ($1.isRunning ? 1 : 0) } }

    // MARK: Asking

    /// The user asked: the card shows while the RPC is in flight.
    public mutating func begin(id: String, kind: SideTaskKind, prompt: String, afterItemID: String?, at now: Date) {
        guard !tasks.contains(where: { $0.id == id }) else { return }
        tasks.append(SideTask(id: id, kind: kind, prompt: prompt, afterItemID: afterItemID, startedAt: now))
    }

    /// The RPC answered with the server's task id.
    public mutating func accept(id: String, taskID: String, at now: Date) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else {
            // The card was dismissed while the RPC was in flight: its result is not wanted.
            ignored.insert(taskID)
            unclaimed[taskID] = nil
            return
        }
        tasks[index].taskID = taskID
        if let early = unclaimed.removeValue(forKey: taskID) { finish(at: index, with: early, at: now) }
        releaseUnclaimedIfNobodyWaits(at: now)
    }

    /// The RPC failed: the card reports it.
    public mutating func reject(id: String, message: String, at now: Date) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].status = .failed(message)
        tasks[index].finishedAt = now
        releaseUnclaimedIfNobodyWaits(at: now)
    }

    // MARK: Results

    /// `btw.complete` / `background.complete`. `afterItemID` is where a card for a task this screen never asked for goes.
    public mutating func receive(_ completion: SideCompletion, afterItemID: String?, at now: Date) {
        let id = completion.taskID
        guard !id.isEmpty, !ignored.contains(id) else { return }
        if let index = tasks.firstIndex(where: { $0.taskID == id }) {
            guard tasks[index].isRunning else { return }  // a redelivered event
            finish(at: index, with: completion, at: now)
        } else if tasks.contains(where: { $0.taskID == nil && $0.isRunning && $0.kind == completion.kind }) {
            // Probably the answer of a task whose RPC reply is still on its way.
            unclaimed[id] = completion
        } else {
            materialize(completion, afterItemID: afterItemID, at: now)
        }
    }

    private mutating func finish(at index: Int, with completion: SideCompletion, at now: Date) {
        if let failure = completion.failure {
            tasks[index].status = .failed(failure)
        } else {
            tasks[index].status = .done
            tasks[index].text = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if tasks[index].prompt.isEmpty, let question = completion.question { tasks[index].prompt = question }
        tasks[index].finishedAt = now
    }

    private mutating func materialize(_ completion: SideCompletion, afterItemID: String?, at now: Date) {
        tasks.append(SideTask(
            id: "side-from-\(completion.taskID)", taskID: completion.taskID, kind: completion.kind,
            prompt: completion.question ?? "", afterItemID: afterItemID, startedAt: now
        ))
        finish(at: tasks.count - 1, with: completion, at: now)
    }

    /// Completions nobody claimed once no task waits for an id are other clients' tasks: they get their own cards.
    private mutating func releaseUnclaimedIfNobodyWaits(at now: Date) {
        guard !tasks.contains(where: { $0.taskID == nil && $0.isRunning }), !unclaimed.isEmpty else { return }
        let leftovers = unclaimed.values.sorted { $0.taskID < $1.taskID }
        unclaimed = [:]
        for completion in leftovers { materialize(completion, afterItemID: tasks.last?.afterItemID, at: now) }
    }

    // MARK: Dismissing

    /// Removes the card. A running task is no longer waited for: its result is dropped when it arrives.
    public mutating func dismiss(id: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let task = tasks.remove(at: index)
        if let taskID = task.taskID { ignored.insert(taskID) }
    }

    /// Removes the cards that are done (the user cleared them).
    public mutating func dismissFinished() {
        for task in tasks where !task.isRunning { dismiss(id: task.id) }
    }
}
