// swiftlint:disable line_length - test rows spell out whole events

import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

@Suite("SideTaskBoard")
struct SideTaskBoardTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let t1 = Date(timeIntervalSince1970: 1_010)

    private func completion(_ kind: SideTaskKind, _ id: String, _ text: String, question: String? = nil) -> SideCompletion {
        SideCompletion(kind: kind, taskID: id, question: question, text: text)
    }

    @Test("a question runs, learns its id and is answered by its event")
    func askAnswer() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .aside, prompt: "which file?", afterItemID: "row-1", at: t0)
        #expect(board.runningCount == 1)
        board.accept(id: "a", taskID: "btw_1", at: t0)
        board.receive(completion(.aside, "btw_1", " src/main.ts \n", question: "which file?"), afterItemID: "row-2", at: t1)
        let task = board.tasks[0]
        #expect(task.status == .done)
        #expect(task.text == "src/main.ts")
        #expect(task.afterItemID == "row-1", "the card stays where it was asked")
        #expect(task.finishedAt == t1)
        #expect(board.runningCount == 0)
    }

    @Test("an event that outruns the RPC answer is held until the id is known")
    func earlyEvent() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .background, prompt: "summarise", afterItemID: nil, at: t0)
        board.receive(completion(.background, "bg_1", "the summary"), afterItemID: nil, at: t0)
        #expect(board.tasks.count == 1)
        #expect(board.tasks[0].status == .running)
        board.accept(id: "a", taskID: "bg_1", at: t1)
        #expect(board.tasks.count == 1)
        #expect(board.tasks[0].status == .done)
        #expect(board.tasks[0].text == "the summary")
    }

    @Test("a result nobody asked for here (another client's task) gets a card of its own")
    func foreignTask() {
        var board = SideTaskBoard()
        board.receive(completion(.aside, "btw_9", "answer", question: "other question"), afterItemID: "row-7", at: t0)
        #expect(board.tasks.count == 1)
        #expect(board.tasks[0].prompt == "other question")
        #expect(board.tasks[0].afterItemID == "row-7")
        #expect(board.tasks[0].status == .done)
        // Redelivery changes nothing.
        board.receive(completion(.aside, "btw_9", "answer again", question: "other question"), afterItemID: "row-8", at: t1)
        #expect(board.tasks.count == 1)
        #expect(board.tasks[0].text == "answer")
    }

    @Test("an early event that belongs to nobody waiting becomes a card once the answers are in")
    func unclaimedIsReleased() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .aside, prompt: "mine", afterItemID: nil, at: t0)
        board.receive(completion(.aside, "btw_other", "theirs", question: "theirs?"), afterItemID: nil, at: t0)
        #expect(board.tasks.count == 1)
        board.accept(id: "a", taskID: "btw_mine", at: t1)
        #expect(board.tasks.count == 2)
        #expect(board.tasks[0].status == .running)
        #expect(board.tasks[1].prompt == "theirs?")
    }

    @Test("a failed side agent reports its reason")
    func failure() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .background, prompt: "p", afterItemID: nil, at: t0)
        board.accept(id: "a", taskID: "bg_1", at: t0)
        board.receive(completion(.background, "bg_1", "error: provider unreachable"), afterItemID: nil, at: t1)
        #expect(board.tasks[0].status == .failed("provider unreachable"))
        #expect(board.runningCount == 0)
    }

    @Test("a rejected RPC fails the card")
    func rejected() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .aside, prompt: "p", afterItemID: nil, at: t0)
        board.reject(id: "a", message: "text required", at: t1)
        #expect(board.tasks[0].status == .failed("text required"))
    }

    @Test("stopping the wait drops the card and the late result")
    func stopWaiting() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .background, prompt: "p", afterItemID: nil, at: t0)
        board.accept(id: "a", taskID: "bg_1", at: t0)
        board.dismiss(id: "a")
        #expect(board.tasks.isEmpty)
        board.receive(completion(.background, "bg_1", "late"), afterItemID: nil, at: t1)
        #expect(board.tasks.isEmpty)
    }

    @Test("dismissing while the RPC is in flight drops the answer too")
    func dismissBeforeAnswer() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .aside, prompt: "p", afterItemID: nil, at: t0)
        board.dismiss(id: "a")
        board.accept(id: "a", taskID: "btw_1", at: t0)
        board.receive(completion(.aside, "btw_1", "late"), afterItemID: nil, at: t1)
        #expect(board.tasks.isEmpty)
    }

    @Test("finished cards can be cleared, running ones stay")
    func clearFinished() {
        var board = SideTaskBoard()
        board.begin(id: "a", kind: .aside, prompt: "done one", afterItemID: nil, at: t0)
        board.accept(id: "a", taskID: "btw_1", at: t0)
        board.receive(completion(.aside, "btw_1", "x"), afterItemID: nil, at: t0)
        board.begin(id: "b", kind: .background, prompt: "running one", afterItemID: nil, at: t0)
        board.dismissFinished()
        #expect(board.tasks.map(\.id) == ["b"])
    }
}

@Suite("Goal and side events")
struct SideEventDecodingTests {
    @Test("goal snapshot: every field, and the empty ones")
    func goalSnapshot() throws {
        let json = try #require(JSONValue.parse("""
        {"control":{"goal":{"title":"Ship it","status":"paused","turns_used":3,"max_turns":20,
        "contract":{"outcome":"Tests pass","verification":""},"subgoals":["a","b"],
        "gates":[{"command":"make test","timeout_seconds":60,"max_retries":2,"attempts":1}],
        "paused_reason":"turn budget","last_verdict":"continue","last_reason":"not yet"},
        "loop":null,"heartbeat":null,"revision":"abc","updated_at":1}}
        """))
        let control = SessionControl(json: json)
        let goal = try #require(control.goal)
        #expect(goal.title == "Ship it")
        #expect(goal.status == .paused)
        #expect(goal.turnsUsed == 3 && goal.maxTurns == 20)
        #expect(goal.subgoals == ["a", "b"])
        #expect(goal.gateCommands == ["make test"])
        #expect(goal.outcome == "Tests pass")
        #expect(goal.pausedReason == "turn budget")
        #expect(goal.lastReason == "not yet")
        #expect(control.revision == "abc")

        let none = SessionControl(json: try #require(JSONValue.parse(#"{"control":{"goal":null,"revision":""}}"#)))
        #expect(none.goal == nil)
    }

    @Test("a resume hands back the continuation prompt")
    func actionResult() throws {
        let json = try #require(JSONValue.parse("""
        {"control":{"goal":{"title":"G","status":"active","turns_used":0,"max_turns":20,"contract":{},"subgoals":[],"gates":[]},
        "revision":"r"},"dispatch":{"type":"send","output":null,"notice":"Goal resumed","message":"Continue toward goal","display":null}}
        """))
        let result = ControlActionResult(json: json)
        #expect(result.message == "Continue toward goal")
        #expect(result.notice == "Goal resumed")
        #expect(result.control.goal?.status == .active)
    }

    private func event(_ line: String) throws -> GatewayEvent {
        guard case let .event(event) = try GatewayFrame.decode(line: line) else { throw EventError() }
        return event
    }

    private struct EventError: Error {}

    @Test("btw.complete and background.complete decode to side completions")
    func sideFrames() throws {
        let btw = try event(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"btw.complete","session_id":"rt","payload":{"task_id":"btw_ab12cd","question":"which?","text":"src/main.ts"}}}"#
        )
        #expect(btw.sessionID == "rt")
        #expect(btw.kind == .sideComplete(SideCompletion(kind: .aside, taskID: "btw_ab12cd", question: "which?", text: "src/main.ts")))
        let bg = try event(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"background.complete","session_id":"rt","payload":{"task_id":"bg_1","text":"done"}}}"#
        )
        #expect(bg.kind == .sideComplete(SideCompletion(kind: .background, taskID: "bg_1", text: "done")))
    }

    @Test("session.control.update decodes the goal")
    func controlFrame() throws {
        let update = try event(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"session.control.update","session_id":"rt","payload":{"control":{"goal":{"title":"G","status":"active","turns_used":1,"max_turns":5,"contract":{},"subgoals":[],"gates":[]},"loop":null,"heartbeat":null,"revision":"r","updated_at":2}}}}"#
        )
        guard case let .sessionControl(control) = update.kind else { throw EventError() }
        #expect(control.goal?.title == "G")
        #expect(control.goal?.turnsUsed == 1)
    }

    @Test("failure text")
    func failureText() {
        #expect(SideCompletion(kind: .aside, taskID: "t", text: "error: boom").failure == "boom")
        #expect(SideCompletion(kind: .aside, taskID: "t", text: "fine").failure == nil)
    }
}
// swiftlint:enable line_length
