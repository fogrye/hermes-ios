// swiftlint:disable line_length - test rows spell out whole events

import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

@Suite("Delegate agents: events and the board")
struct SubagentBoardTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    private func event(_ type: String, _ payload: String, session: String = "s1") throws -> DelegateAgent {
        let line = #"{"jsonrpc":"2.0","method":"event","params":{"type":"\#(type)","session_id":"\#(session)","payload":\#(payload)}}"#
        guard case let .event(decoded) = try GatewayFrame.decode(line: line), case let .subagent(agent) = decoded.kind else {
            Issue.record("subagent event expected")
            return DelegateAgent(id: "")
        }
        #expect(!decoded.kind.changesTranscript)
        return agent
    }

    @Test("spawn_requested queues, start runs, a tool names the current tool, complete ends it")
    func lifecycle() throws {
        let spawn = try event("subagent.spawn_requested", #"{"goal":"Check requests","task_count":2,"task_index":0,"subagent_id":"sa-0-abc","text":"Check requests"}"#)
        #expect(spawn.status == .queued && spawn.id == "sa-0-abc" && spawn.hasGatewayID && spawn.taskCount == 2)
        let start = try event("subagent.start", #"{"goal":"Check requests","task_count":2,"task_index":0,"subagent_id":"sa-0-abc","model":"m1","delegation_id":"d1"}"#)
        let tool = try event("subagent.tool", #"{"goal":"Check requests","task_count":2,"task_index":0,"subagent_id":"sa-0-abc","tool_name":"skill_view","text":"SKILL.md"}"#)
        let done = try event("subagent.complete", #"{"goal":"Check requests","task_count":2,"task_index":0,"subagent_id":"sa-0-abc","status":"completed","summary":"Both approved","duration_seconds":12.4}"#)
        #expect(start.status == .running && tool.status == .running && tool.currentTool == "skill_view")
        #expect(done.status == .completed && done.summary == "Both approved")
        var board = SubagentBoard()
        for (offset, update) in [spawn, start, tool, done].enumerated() {
            board.apply(update, afterItemID: "row-1", at: t0.addingTimeInterval(Double(offset) * 10))
        }
        #expect(board.agents.count == 1, "one agent, one card slot")
        let agent = board.agents[0]
        #expect(agent.status == .completed && agent.currentTool == nil && agent.model == "m1")
        #expect(agent.startedAt == t0 && agent.finishedAt == t0.addingTimeInterval(30), "the timer runs from the first event seen")
        #expect(agent.stream.map(\.kind) == [.summary, .tool, .summary])
    }

    @Test("failed, error, timeout and interrupted end an agent; the reason is the summary (or the timeout)")
    func endings() throws {
        let failed = try event("subagent.complete", #"{"goal":"g","task_count":1,"task_index":0,"subagent_id":"a","status":"failed","summary":"HTTP 400 from provider"}"#)
        let error = try event("subagent.complete", #"{"goal":"g","task_count":1,"task_index":0,"subagent_id":"a","status":"error","summary":"boom","failure_reason":"auth"}"#)
        let timeout = try event("subagent.complete", #"{"goal":"g","task_count":1,"task_index":0,"subagent_id":"a","status":"timeout","duration_seconds":120.2}"#)
        let stopped = try event("subagent.complete", #"{"goal":"g","task_count":1,"task_index":0,"subagent_id":"a","status":"interrupted","summary":"stopped"}"#)
        #expect(failed.status == .failed && failed.failureReason == "HTTP 400 from provider")
        #expect(error.status == .failed && error.failureReason == "auth")
        #expect(timeout.status == .failed && timeout.failureReason == "Timed out after 120 s")
        #expect(stopped.status == .interrupted && stopped.failureReason == nil)
        #expect(try event("subagent.fail", #"{"id":"a"}"#).status == .failed)
        #expect(try event("subagent.complete", #"{"id":"a","summary":"Done"}"#).status == .completed)
    }

    @Test("the id falls back: subagent_id, id/agent_id, delegation#slot, session#slot:goal")
    func idChain() throws {
        #expect(try event("subagent.start", #"{"subagent_id":"sa","id":"x","goal":"g"}"#).id == "sa")
        #expect(try event("subagent.start", #"{"agent_id":"ag","goal":"g"}"#).id == "ag")
        let slot = try event("subagent.tool", #"{"delegation_id":"d9","task_index":2}"#)
        #expect(slot.id == "s1/d9#2" && !slot.hasGatewayID)
        #expect(try event("subagent.start", #"{"goal":"Fix it","task_index":1}"#).id == "s1/#1:Fix it")
    }

    @Test("a finished agent stays finished, a running one is not queued again, blank fields keep what was said")
    func mergeRules() throws {
        var board = SubagentBoard()
        board.apply(try event("subagent.start", #"{"subagent_id":"a","goal":"Find it","model":"m","task_count":1}"#), afterItemID: nil, at: t0)
        board.apply(try event("subagent.spawn_requested", #"{"subagent_id":"a","goal":"","task_count":1}"#), afterItemID: nil, at: t0)
        #expect(board.agents[0].status == .running && board.agents[0].goal == "Find it" && board.agents[0].model == "m")
        board.apply(try event("subagent.complete", #"{"subagent_id":"a","status":"completed","summary":"ok"}"#), afterItemID: nil, at: t0.addingTimeInterval(5))
        board.apply(try event("subagent.progress", #"{"subagent_id":"a","text":"late","tool_name":"x"}"#), afterItemID: nil, at: t0.addingTimeInterval(6))
        let agent = board.agents[0]
        #expect(agent.status == .completed && agent.currentTool == nil && agent.summary == "ok" && agent.finishedAt == t0.addingTimeInterval(5))
    }

    @Test("the stream keeps the last 20 lines")
    func streamCap() throws {
        var board = SubagentBoard()
        for number in 0 ..< 30 {
            board.apply(try event("subagent.tool", #"{"subagent_id":"a","text":"line \#(number)"}"#), afterItemID: nil, at: t0)
        }
        let lines = board.agents[0].stream
        #expect(lines.count == 20 && lines.first?.text == "line 10" && lines.last?.text == "line 29")
        #expect(Set(lines.map(\.id)).count == 20)
    }

    @Test("a delegation is one card with all its slots from the first event; two delegations are two cards")
    func groups() throws {
        var board = SubagentBoard()
        board.apply(try event("subagent.spawn_requested", #"{"subagent_id":"a","goal":"one","task_count":3,"task_index":1,"delegation_id":"d1"}"#), afterItemID: "row-4", at: t0)
        var group = try #require(board.groups.first)
        #expect(group.count == 3 && group.afterItemID == "row-4")
        #expect(group.agents.map(\.status) == [.queued, .queued, .queued] && group.agents[1].goal == "one")
        #expect(group.agents[0].id == "d1#slot0")
        board.apply(try event("subagent.spawn_requested", #"{"subagent_id":"b","goal":"two","task_count":1,"task_index":0,"delegation_id":"d2"}"#), afterItemID: "row-9", at: t0)
        #expect(board.groups.map(\.id) == ["d1", "d2"], "a delegation id seen from the first event is the card key")
        board.apply(try event("subagent.start", #"{"subagent_id":"a","goal":"one","task_count":3,"task_index":1}"#), afterItemID: "row-9", at: t0)
        group = board.groups[0]
        #expect(group.phase == .live && group.activeCount == 3 && group.settledCount == 0)
    }

    @Test("agents that arrive before their delegation id share a card; the id moves them to it")
    func lateDelegationID() throws {
        var board = SubagentBoard()
        board.apply(try event("subagent.spawn_requested", #"{"subagent_id":"a","goal":"x","task_count":2,"task_index":0}"#), afterItemID: nil, at: t0)
        board.apply(try event("subagent.spawn_requested", #"{"subagent_id":"b","goal":"y","task_count":2,"task_index":1}"#), afterItemID: nil, at: t0)
        #expect(board.groups.count == 1 && board.groups[0].count == 2)
        board.apply(try event("subagent.start", #"{"subagent_id":"a","goal":"x","task_count":2,"task_index":0,"delegation_id":"d1"}"#), afterItemID: nil, at: t0)
        #expect(board.groups.map(\.id) == ["batch-1"] && board.groups[0].agents.map(\.id) == ["a", "b"], "the card keeps its first key")
        board.apply(try event("subagent.start", #"{"subagent_id":"c","goal":"z","task_count":1,"task_index":0,"delegation_id":"d1"}"#), afterItemID: nil, at: t0)
        #expect(board.groups.count == 1, "a later agent of delegation d1 joins the same card")
    }

    @Test("phase and header numbers: live, all completed (folds), a failed or stopped agent (stays open)")
    func phases() throws {
        var board = SubagentBoard()
        func send(_ id: String, _ index: Int, _ status: String, at seconds: Double) throws {
            board.apply(try event("subagent.complete", #"{"subagent_id":"\#(id)","goal":"g\#(index)","task_count":3,"task_index":\#(index),"delegation_id":"d","status":"\#(status)"}"#), afterItemID: nil, at: t0.addingTimeInterval(seconds))
        }
        try send("a", 0, "running", at: 0)
        try send("b", 1, "running", at: 1)
        try send("c", 2, "running", at: 2)
        try send("a", 0, "completed", at: 38)
        #expect(board.groups[0].settledCount == 1 && board.groups[0].phase == .live && board.activeCount == 2)
        try send("b", 1, "completed", at: 46)
        try send("c", 2, "completed", at: 126)
        #expect(board.groups[0].phase == .folded && board.groups[0].allCompleted)
        #expect(board.groups[0].elapsed(now: t0.addingTimeInterval(999)) == 126)
        try send("c", 2, "failed", at: 130)
        #expect(board.groups[0].phase == .folded, "the first end an agent reports is its end")
        try send("d", 0, "interrupted", at: 130)
        #expect(board.groups.count == 1)
    }

    @Test("a stopped or failed agent keeps the card open")
    func needsLook() throws {
        var board = SubagentBoard()
        board.apply(try event("subagent.complete", #"{"subagent_id":"a","task_count":2,"task_index":0,"delegation_id":"d","status":"completed"}"#), afterItemID: nil, at: t0)
        board.apply(try event("subagent.complete", #"{"subagent_id":"b","task_count":2,"task_index":1,"delegation_id":"d","status":"interrupted"}"#), afterItemID: nil, at: t0)
        #expect(board.groups[0].phase == .needsLook && board.groups[0].failedCount == 0)
    }

    @Test("Steer and Stop show only for a live agent with Hermes' own id")
    func steerable() throws {
        let live = try event("subagent.start", #"{"subagent_id":"a","goal":"g"}"#)
        #expect(live.isSteerable)
        let tool = try event("subagent.tool", #"{"subagent_id":"a","tool_name":"search_files","text":"App/ queue"}"#)
        #expect(tool.stream.first?.text == "search_files App/ queue", "the tool's line names the tool, then its preview")
        #expect(!(try event("subagent.start", #"{"id":"x","goal":"g"}"#)).isSteerable, "no subagent_id: nothing to steer")
        #expect(!(try event("subagent.complete", #"{"subagent_id":"a","status":"completed"}"#)).isSteerable)
        #expect(!(try event("subagent.complete", #"{"subagent_id":"a","status":"interrupted"}"#)).isSteerable)
    }
}
// swiftlint:enable line_length
