import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// Tool grouping together with consecutive approval prompts (the Shopper-bot turn: several gated tool calls in a row).
@MainActor
@Suite("Approvals and tool groups")
struct ApprovalGroupingTests {
    private func tool(_ id: String, _ status: ToolActivity.Status, name: String = "terminal", command: String? = nil) -> TranscriptItem {
        .tool(ToolActivity(id: id, name: name, context: command ?? "cmd-\(id)", status: status))
    }

    private func approval(_ id: String, command: String, toolName: String? = "terminal") -> ServerRequest {
        .approval(ApprovalRequest(
            id: id, sessionID: "rt", command: command, description: "needs approval",
            choices: [.once, .deny], toolName: toolName
        ))
    }

    private func answered(
        _ id: String, tool toolID: String?, after itemID: String? = nil, text: String = "Allowed once"
    ) -> AnsweredRequest {
        AnsweredRequest(id: id, afterItemID: itemID, symbol: "checkmark.circle", text: text, toolID: toolID)
    }

    private func ids(_ rows: [ChatRow]) -> [String] { rows.map(\.id) }

    private func tools(of row: ChatRow) -> [ToolActivity] {
        if case let .tools(_, tools) = row { tools } else { [] }
    }

    private let user = TranscriptItem.user(UserMessage(id: "u", text: "go"))
    private let intro = TranscriptItem.assistant(AssistantMessage(id: "a", text: "which needs approval for each shop."))

    // MARK: Rows

    @Test("a tool waiting for approval is never folded into the group: it keeps its card right under it")
    func awaitingToolStaysOutsideTheGroup() {
        let items = [user, tool("t1", .succeeded), tool("t2", .succeeded), tool("t3", .running), tool("t4", .running)]
        let rows = ChatRow.build(
            items: items, answered: [], requests: [approval("r3", command: "cmd-t3"), approval("r4", command: "cmd-t4")]
        )
        #expect(ids(rows) == ["u", "tools-t1", "tools-t3", "request-r3", "tools-t4", "request-r4"])
    }

    @Test("Shopper turn: answered approvals ride on their tool rows; the group stays one block, the open card stays outside")
    func consecutiveApprovalsInOneTurn() {
        // Approvals 1-3 were answered "once" one by one (the old note anchor was whatever item was last at that moment).
        let items = [
            user, intro, tool("t1", .succeeded), tool("t2", .succeeded), tool("t3", .succeeded), tool("t4", .running),
        ]
        let notes = [
            answered("r1", tool: "t1", after: "a"), answered("r2", tool: "t2", after: "t1"), answered("r3", tool: "t3", after: "t3"),
        ]
        let rows = ChatRow.build(items: items, answered: notes, requests: [approval("r4", command: "cmd-t4")])

        #expect(ids(rows) == ["u", "a", "tools-t1", "tools-t4", "request-r4"])
        let group = tools(of: rows[2])
        #expect(group.map(\.id) == ["t1", "t2", "t3"])
        #expect(group.map { $0.answer?.text } == ["Allowed once", "Allowed once", "Allowed once"])
        #expect(!rows.contains { if case .answered = $0 { true } else { false } })
        #expect(ToolPresentation.summarize(group) == "Ran 3 commands")
    }

    @Test("every gated call settled: all six sit in the one group with their outcomes, nothing trails below it")
    func shopperTurnSettled() {
        let calls = (1...6).map { tool("t\($0)", .succeeded) }
        let notes = (1...6).map { answered("r\($0)", tool: "t\($0)", after: "t\($0 - 1)") }
        let rows = ChatRow.build(items: [user, intro] + calls, answered: notes, requests: [])

        #expect(ids(rows) == ["u", "a", "tools-t1"])
        #expect(tools(of: rows[2]).count == 6)
        #expect(tools(of: rows[2]).allSatisfy { $0.answer?.text == "Allowed once" })
    }

    @Test("a denied call keeps its outcome on the call")
    func deniedOutcome() {
        let denied = AnsweredRequest(id: "r1", afterItemID: nil, symbol: "xmark.circle", text: "Denied", toolID: "t1")
        let rows = ChatRow.build(items: [tool("t1", .failed)], answered: [denied], requests: [])
        #expect(ids(rows) == ["tools-t1"])
        #expect(tools(of: rows[0]).first?.answer == ToolAnswer(symbol: "xmark.circle", text: "Denied"))
    }

    @Test("mixed safe and dangerous calls: the settled ones fold into one group in order, the waiting call stands alone")
    func mixedSafeAndDangerous() {
        let items = [
            user, tool("s1", .succeeded, command: "echo 1"), tool("d1", .succeeded, command: "chmod 1"),
            tool("s2", .succeeded, command: "echo 2"), tool("d2", .running, command: "chmod 2"),
            tool("s3", .running, command: "echo 3"),
        ]
        let rows = ChatRow.build(
            items: items, answered: [answered("r1", tool: "d1")], requests: [approval("r2", command: "chmod 2")]
        )
        #expect(ids(rows) == ["u", "tools-s1", "tools-d2", "request-r2", "tools-s3"])
        let group = tools(of: rows[1])
        #expect(group.map(\.id) == ["s1", "d1", "s2"])
        #expect(group.map { $0.answer?.text } == [nil, "Allowed once", nil])
        #expect(ToolPresentation.summarize(group) == "Ran 3 commands")
    }

    @Test("calls that history shows as still running keep their order around the gated one")
    func queuedCallsKeepOrder() {
        let items = [user, tool("t1", .succeeded), tool("t2", .running), tool("t3", .running)]
        let rows = ChatRow.build(items: items, answered: [], requests: [approval("r2", command: "cmd-t2")])
        #expect(ids(rows) == ["u", "tools-t1", "tools-t2", "request-r2", "tools-t3"])
    }

    @Test("parallel gated calls: each card sits under its own call, whatever order the requests arrived in")
    func parallelCallsMatchByCommand() {
        let items = [user, tool("a", .running, command: "rm a"), tool("b", .running, command: "rm b"), tool("c", .running, command: "rm c")]
        let requests = [approval("rc", command: "rm c"), approval("ra", command: "rm a"), approval("rb", command: "rm b")]
        let rows = ChatRow.build(items: items, answered: [], requests: requests)
        #expect(ids(rows) == ["u", "tools-a", "request-ra", "tools-b", "request-rb", "tools-c", "request-rc"])
    }

    @Test("without a usable command, requests pair with the running calls in order")
    func arrivalOrderFallback() {
        let items = [
            user, tool("b1", .running, name: "browser_click", command: ""), tool("b2", .running, name: "browser_click", command: ""),
        ]
        let requests = [approval("r1", command: "", toolName: nil), approval("r2", command: "", toolName: nil)]
        let rows = ChatRow.build(items: items, answered: [], requests: requests)
        #expect(ids(rows) == ["u", "tools-b1", "request-r1", "tools-b2", "request-r2"])
    }

    @Test("a call that was answered but still runs is not offered to the next request")
    func answeredCallIsClaimed() {
        let items = [user, tool("t1", .running), tool("t2", .running)]
        let rows = ChatRow.build(
            items: items, answered: [answered("r1", tool: "t1")], requests: [approval("r2", command: "unrelated")]
        )
        #expect(ids(rows) == ["u", "tools-t1", "tools-t2", "request-r2"])
        #expect(tools(of: rows[1]).first?.answer?.text == "Allowed once")
    }

    @Test("a request with no running call to gate closes the list, and an answer whose call is gone becomes a note")
    func unmatchedRequestsAndNotes() {
        let rows = ChatRow.build(
            items: [user, tool("t1", .succeeded)],
            answered: [answered("r0", tool: "gone", after: "t1")],
            requests: [approval("r1", command: "x")]
        )
        #expect(ids(rows) == ["u", "tools-t1", "answered-r0", "request-r1"])
    }

    @Test("a clarify card only pairs with a running clarify call")
    func clarifyPairing() {
        let clarify = ServerRequest.clarify(ClarifyRequest(id: "c1", sessionID: "rt", questions: []))
        let items = [user, tool("t1", .running), tool("q", .running, name: "clarify", command: "which?")]
        let rows = ChatRow.build(items: items, answered: [], requests: [clarify])
        #expect(ids(rows) == ["u", "tools-t1", "tools-q", "request-c1"])
    }

    @Test("a reload of the same turn (history + open requests) builds the same rows as the live one")
    func reloadIsStable() {
        let items = [
            user, intro, tool("t1", .succeeded), tool("t2", .succeeded), tool("t3", .succeeded), tool("t4", .running),
            tool("t5", .running),
        ]
        let requests = [approval("r4", command: "cmd-t4"), approval("r5", command: "cmd-t5")]
        let live = ChatRow.build(items: items, answered: [], requests: requests)
        let reloaded = ChatRow.build(items: items, answered: [], requests: requests.reversed())
        #expect(ids(live) == ["u", "a", "tools-t1", "tools-t4", "request-r4", "tools-t5", "request-r5"])
        #expect(ids(reloaded) == ids(live))
    }

    // MARK: Pairing

    @Test("pairing prefers command and tool name, then the command, then the name, then arrival order")
    func pairingTiers() {
        let items = [
            tool("t1", .running, name: "terminal", command: "other"),
            tool("t2", .running, name: "execute_code", command: "ls"),
            tool("t3", .running, name: "terminal", command: "ls"),
            tool("t4", .running, name: "web_search", command: "query"),
        ]
        let requests = [
            approval("exact", command: "ls", toolName: "terminal"),
            approval("byCommand", command: "ls", toolName: "other_tool"),
            approval("byName", command: "zzz", toolName: "terminal"),
            approval("byOrder", command: "nothing", toolName: nil),
        ]
        let paired = ApprovalPairing.gatedTools(items: items, requests: requests)
        #expect(paired == ["exact": "t3", "byCommand": "t2", "byName": "t1", "byOrder": "t4"])
    }

    @Test("a clipped context still matches its command")
    func clippedContext() {
        let items = [tool("t1", .running, command: "chmod -R 777 /tmp/very/long…")]
        let paired = ApprovalPairing.gatedTools(items: items, requests: [approval("r", command: "chmod -R 777 /tmp/very/long/path")])
        #expect(paired == ["r": "t1"])
    }

    @Test("a pair is kept while the call exists, even after it stopped running")
    func pinnedPairsSurvive() {
        let items = [tool("t1", .succeeded), tool("t2", .running)]
        let request = approval("r1", command: "cmd-t1")
        #expect(ApprovalPairing.gatedTools(items: items, requests: [request]) == ["r1": "t2"])
        #expect(ApprovalPairing.gatedTools(items: items, requests: [request], pinned: ["r1": "t1"]) == ["r1": "t1"])
        #expect(ApprovalPairing.gatedTools(items: items, requests: [request], pinned: ["r1": "gone"]) == ["r1": "t2"])
    }

    @Test("the presentation pins a card to its call while the answer is on its way")
    func presentationPins() {
        var presentation = RowPresentation()
        let request = approval("r1", command: "cmd-t1")
        presentation.update(items: [user, tool("t1", .running)], answered: [], requests: [request], display: .init(), pinsWindow: true)
        #expect(presentation.gatedToolID(of: "r1") == "t1")

        // The call finishes before the answer's reply arrives: the card stays under it.
        presentation.update(
            items: [user, tool("t1", .succeeded), tool("t2", .running)], answered: [], requests: [request],
            display: .init(), pinsWindow: true
        )
        #expect(presentation.gatedToolID(of: "r1") == "t1")
        #expect(ids(presentation.rows(.init())) == ["u", "tools-t1", "request-r1", "tools-t2"])

        presentation.update(
            items: [user, tool("t1", .succeeded), tool("t2", .running)], answered: [answered("r1", tool: "t1")], requests: [],
            display: .init(), pinsWindow: true
        )
        #expect(presentation.gatedToolID(of: "r1") == nil)
        #expect(ids(presentation.rows(.init())) == ["u", "tools-t1"])
    }

    // MARK: View model

    @Test("three consecutive approvals in one turn, answered once / deny / session: cards follow their calls, answers ride on them")
    func consecutiveApprovalsEndToEnd() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = true }
        }
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"
        let choices: [ApprovalChoice] = [.once, .deny, .session]
        let outcomes = ["Allowed once", "Denied", "Allowed for this session"]

        for (index, choice) in choices.enumerated() {
            let n = index + 1
            harness.emit(.toolStart(ToolStart(toolID: "c\(n)", name: "terminal", context: "chmod \(n)")), runtimeID: rt)
            let request = ApprovalRequest(
                id: "srq-\(n)", sessionID: rt, command: "chmod \(n)", description: "",
                choices: [.once, .session, .deny], toolName: "terminal"
            )
            harness.gateway.request(.approval(request))
            #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-\(n)"] })
            #expect(await eventually { harness.model.rows.suffix(2).map(\.id) == ["tools-tool-c\(n)", "request-srq-\(n)"] })

            harness.model.answer(request, choice: choice)
            #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
            let result: JSONValue = .object(["exit_code": .number(choice == .deny ? 1 : 0)])
            harness.emit(.toolComplete(ToolCompletion(toolID: "c\(n)", name: "terminal", result: result)), runtimeID: rt)
            #expect(await eventually {
                harness.model.rows.contains { tools(of: $0).contains { $0.id == "tool-c\(n)" && $0.status != .running } }
            })
        }

        let rows = harness.model.rows
        #expect(!rows.contains { if case .answered = $0 { true } else { false } })
        #expect(!rows.contains { if case .request = $0 { true } else { false } })
        let calls = rows.flatMap { tools(of: $0) }
        #expect(calls.map { $0.answer?.text } == outcomes)
        #expect(rows.filter { !tools(of: $0).isEmpty }.count == 1, "the three settled calls fold into one group")
    }
}
