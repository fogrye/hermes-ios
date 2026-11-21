import Foundation
import HermesChat
import HermesCore

/// What every session this socket is attached to is doing right now, derived from the gateway's events and requests:
/// the pure state machine behind the Live Activity. It keeps no text of the reply, only the step the turn is in.
///
/// The rules mirror the chat transcript's reducer: events carry a per-session sequence number (an older one is a replay),
/// a turn that settled is reopened only by a `message.start` of another turn, and an unseen session that streams is a
/// turn the app attached to in the middle.
nonisolated struct TurnTracker {
    enum Step: Equatable {
        case thinking
        case tool(title: String, symbol: String)
        case writing
    }

    enum Outcome: Equatable {
        case done(excerpt: String?)
        case failed(message: String?)
        case stopped
        /// The turn is over but nothing saw how it ended: the socket was away (a server that restarted kills its turns
        /// without a word), and `session.resume` only says that nothing runs. Neither "Finished" nor "Failed".
        case ended
    }

    struct Turn: Equatable {
        var runtimeID: String
        var startedAt: Date
        var turnID: String?
        var step: Step = .thinking
        /// Tool the step shows (a completed tool clears the step only if it is this one).
        var toolID: String?
        /// Approval and clarify requests the server waits on, oldest first.
        var requests: [ServerRequest] = []

        /// The request the activity shows: the oldest one.
        var request: ServerRequest? { requests.first }
    }

    enum Change: Equatable {
        case started(runtimeID: String)
        case updated(runtimeID: String)
        case finished(runtimeID: String, Outcome)
    }

    private struct Settled {
        var turnID: String?
    }

    private(set) var turns: [String: Turn] = [:]
    private var lastSeq: [String: Int] = [:]
    private var settled: [String: Settled] = [:]

    func turn(runtimeID: String) -> Turn? { turns[runtimeID] }

    // MARK: Events

    mutating func apply(_ event: GatewayEvent, now: Date) -> Change? {
        switch event.kind {
        case let .requestCancelled(requestID):
            return withdraw { $0.id == requestID }
        case let .approvalCancelled(requestIDs):
            return withdraw { $0.isWithdrawn(byQueueIDs: requestIDs, sessionID: event.sessionID) }
        default:
            break
        }
        guard let runtimeID = event.sessionID, !runtimeID.isEmpty else { return nil }
        if let seq = event.seq {
            if let last = lastSeq[runtimeID], seq <= last { return nil }
            lastSeq[runtimeID] = seq
        }
        switch event.kind {
        case let .messageStart(turnID):
            if let turnID, settled[runtimeID]?.turnID == turnID { return nil }
            if var turn = turns[runtimeID] {
                // The same turn announced again (replay): keep going; another one replaces the old.
                if turn.turnID == turnID || turnID == nil { return nil }
                turn.turnID = turnID
                turns[runtimeID] = turn
                return .updated(runtimeID: runtimeID)
            }
            return begin(runtimeID, turnID: turnID, startedAt: now)
        case .messageComplete(let completion):
            return finish(runtimeID, outcome(of: completion))
        case let .error(message):
            return finish(runtimeID, .failed(message: message))
        case let .sessionInfo(_, _, running, _, _, turnStartedAt):
            if running == false { return finish(runtimeID, .done(excerpt: nil)) }
            guard running == true else { return nil }
            if turns[runtimeID] == nil, settled[runtimeID] == nil {
                return begin(runtimeID, turnID: nil, startedAt: turnStartedAt.map { min($0, now) } ?? now)
            }
            if let turnStartedAt { anchor(runtimeID: runtimeID, startedAt: turnStartedAt, now: now) }
            return nil
        default:
            return progress(event, runtimeID: runtimeID, now: now)
        }
    }

    /// A step, a tool or the reply moved on.
    private mutating func progress(_ event: GatewayEvent, runtimeID: String, now: Date) -> Change? {
        let isProgress: Bool
        switch event.kind {
        case .reasoningDelta, .reasoningAvailable, .thinkingStatus, .toolGenerating, .toolStart, .toolComplete,
             .messageDelta, .messageInterim, .statusUpdate:
            isProgress = true
        default:
            isProgress = false
        }
        guard isProgress else { return nil }
        // A settled session stays settled until a `message.start`; one never seen is a turn joined mid-way.
        if turns[runtimeID] == nil {
            guard settled[runtimeID] == nil else { return nil }
            _ = begin(runtimeID, turnID: nil, startedAt: now)
        }
        guard var turn = turns[runtimeID] else { return nil }
        let before = turn
        switch event.kind {
        case .reasoningDelta, .thinkingStatus, .reasoningAvailable:
            if case .tool = turn.step { break }
            turn.step = .thinking
        case let .toolGenerating(name):
            turn.step = .tool(title: "\(ToolPresentation.presentVerb(forToolNamed: name)) \(Self.humanize(name))…", symbol: "wrench.and.screwdriver")
            turn.toolID = nil
        case let .toolStart(start):
            let description = ToolPresentation.describe(ToolActivity(
                id: start.toolID, name: start.name, context: start.context, arguments: start.args, status: .running
            ))
            turn.step = .tool(title: description.title, symbol: description.symbol)
            turn.toolID = start.toolID
        case let .toolComplete(completion):
            if turn.toolID == nil || turn.toolID == completion.toolID {
                turn.step = .thinking
                turn.toolID = nil
            }
            // The tool ran, so whatever it waited on was answered.
            turn.requests.removeAll()
        case let .messageDelta(text, _, _):
            guard text != nil else { break }
            turn.step = .writing
            turn.toolID = nil
            turn.requests.removeAll()
        default:
            break
        }
        guard turn != before else { return nil }
        turns[runtimeID] = turn
        return .updated(runtimeID: runtimeID)
    }

    // MARK: Requests

    mutating func apply(_ request: ServerRequest, now: Date) -> Change? {
        guard let runtimeID = request.sessionID, !runtimeID.isEmpty else { return nil }
        // The operation settled (answered, skipped, timed out): nothing waits for the user any more.
        if request.isSettledConnection { return resolve(requestID: request.id) }
        if turns[runtimeID] == nil { _ = begin(runtimeID, turnID: nil, startedAt: now) }
        guard var turn = turns[runtimeID], !turn.requests.contains(where: { $0.id == request.id }) else { return nil }
        turn.requests.append(request)
        turns[runtimeID] = turn
        return .updated(runtimeID: runtimeID)
    }

    /// The request was answered (here or elsewhere) or no longer exists.
    mutating func resolve(requestID: String) -> Change? {
        withdraw { $0.id == requestID }
    }

    /// `session.resume` listed what the server waits on: that list replaces everything known about the session.
    mutating func replaceRequests(runtimeID: String, with open: [ServerRequest]) -> Change? {
        guard var turn = turns[runtimeID], turn.requests != open else { return nil }
        turn.requests = open
        turns[runtimeID] = turn
        return .updated(runtimeID: runtimeID)
    }

    // MARK: Turn lifecycle

    /// Starts tracking a turn found by other means (`session.resume` said it runs). `startedAt` is the gateway's
    /// `turn_started_at` when it sent one (a time in the future counts as `now`), else the moment it was found.
    mutating func adopt(runtimeID: String, startedAt: Date?, now: Date = .now, requests: [ServerRequest]) -> Change? {
        guard turns[runtimeID] == nil else { return replaceRequests(runtimeID: runtimeID, with: requests) }
        settled[runtimeID] = nil
        turns[runtimeID] = Turn(runtimeID: runtimeID, startedAt: min(startedAt ?? now, now), requests: requests)
        return .started(runtimeID: runtimeID)
    }

    /// The gateway named the running turn's start (`turn_started_at` of `session.info` or `session.resume`): the turn counts
    /// from there, whoever saw it begin, so an activity started later shows the same time as the chat. A time in the future
    /// (the server's clock ahead) counts as `now`. Changes nothing the activity shows by itself.
    mutating func anchor(runtimeID: String, startedAt: Date, now: Date) {
        guard var turn = turns[runtimeID] else { return }
        turn.startedAt = min(startedAt, now)
        turns[runtimeID] = turn
    }

    /// The turn ended without an event (found out by `session.resume` / `session.active_list`).
    mutating func finish(_ runtimeID: String, _ outcome: Outcome) -> Change? {
        guard let turn = turns.removeValue(forKey: runtimeID) else { return nil }
        settled[runtimeID] = Settled(turnID: turn.turnID)
        return .finished(runtimeID: runtimeID, outcome)
    }

    mutating func removeAll() {
        turns = [:]
        lastSeq = [:]
        settled = [:]
    }

    // MARK: Internals

    private mutating func begin(_ runtimeID: String, turnID: String?, startedAt: Date) -> Change {
        settled[runtimeID] = nil
        turns[runtimeID] = Turn(runtimeID: runtimeID, startedAt: startedAt, turnID: turnID)
        return .started(runtimeID: runtimeID)
    }

    private mutating func withdraw(where matches: (ServerRequest) -> Bool) -> Change? {
        for (runtimeID, var turn) in turns where turn.requests.contains(where: matches) {
            turn.requests.removeAll(where: matches)
            turns[runtimeID] = turn
            return .updated(runtimeID: runtimeID)
        }
        return nil
    }

    private func outcome(of completion: MessageCompletion) -> Outcome {
        switch completion.status {
        case .complete: .done(excerpt: completion.text)
        case .error: .failed(message: completion.errorMessage ?? completion.text)
        case .interrupted: .stopped
        }
    }

    /// "web_search" → "web search".
    static func humanize(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: " ")
    }
}
