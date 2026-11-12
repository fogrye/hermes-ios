import Foundation
import HermesChat
import HermesCore
import Observation
import Synchronization
import Testing
@testable import Hermes

/// Settings → Chat → "Show Tool Calls": what it hides (the tool rows of a stream and of a stored history alike, and the
/// names of tools in every live line), what it never hides, and that it takes effect at once.
@MainActor
@Suite("Show Tool Calls")
struct ToolCallVisibilityTests {
    private let base = Date(timeIntervalSince1970: 4_000_000)
    private let hidden = RowPresentation.Display(showReasoning: true, showTools: false)
    private let shown = RowPresentation.Display()

    private func tool(_ id: String, _ status: ToolActivity.Status) -> TranscriptItem {
        .tool(ToolActivity(id: id, name: "terminal", context: "cmd-\(id)", status: status))
    }

    private func toolIDs(_ rows: [ChatRow]) -> [String] {
        rows.flatMap { row -> [String] in
            if case let .tools(_, tools) = row { tools.map(\.id) } else { [] }
        }
    }

    private func visibleRows(_ items: [TranscriptItem], requests: [ServerRequest] = [], _ display: RowPresentation.Display) -> [ChatRow] {
        ChatRow.build(items: items, answered: [], requests: requests).compactMap(display.shown)
    }

    // MARK: Rows

    @Test("hidden: running, finished and grouped tool rows go, a failed call stays, nothing else is touched")
    func rowsUnderTheSwitch() {
        let items: [TranscriptItem] = [
            .user(UserMessage(id: "u", text: "go")),
            tool("a", .succeeded), tool("b", .failed), tool("c", .succeeded), tool("d", .running),
            .assistant(AssistantMessage(id: "r", text: "done")),
        ]
        #expect(toolIDs(visibleRows(items, shown)) == ["a", "b", "c", "d"])
        let rows = visibleRows(items, hidden)
        #expect(toolIDs(rows) == ["b"], "only the failed call of the group stays")
        #expect(rows.map(\.id) == ["u", "tools-a", "r"], "the user's message and the reply are never filtered")
    }

    @Test("hidden: a running tool alone has no row, and no row is left for a group that has nothing failed")
    func nothingLeftBehind() {
        #expect(visibleRows([tool("a", .running)], hidden).isEmpty)
        #expect(visibleRows([tool("a", .succeeded), tool("b", .succeeded), tool("c", .succeeded)], hidden).isEmpty)
    }

    @Test("hidden: the card of a call that waits for its approval stays")
    func cardsStay() {
        let approval = ServerRequest.approval(ApprovalRequest(
            id: "r1", sessionID: "rt", command: "cmd-a", description: "needs approval", choices: [.once, .deny], toolName: "terminal"
        ))
        let rows = visibleRows([.user(UserMessage(id: "u", text: "go")), tool("a", .running)], requests: [approval], hidden)
        #expect(rows.map(\.id) == ["u", "request-r1"], "the call is hidden, its card is not")
    }

    @Test("a stream and the stored history of the same turn show the same tool rows under the same switch")
    func streamAndHistoryAgree() {
        var live = ChatTranscript()
        let kinds: [GatewayEvent.Kind] = [
            .messageStart(turnID: "t"),
            .toolStart(ToolStart(toolID: "ok", name: "terminal", context: "echo hi", args: .object(["command": .string("echo hi")]))),
            .toolComplete(ToolCompletion(toolID: "ok", name: "terminal", result: .object(["exit_code": .number(0)]))),
            .toolStart(ToolStart(toolID: "bad", name: "terminal", context: "false", args: .object(["command": .string("false")]))),
            .toolComplete(ToolCompletion(toolID: "bad", name: "terminal", result: .object(["exit_code": .number(1)]))),
            .toolStart(ToolStart(toolID: "slow", name: "terminal", context: "sleep 9", args: .object(["command": .string("sleep 9")]))),
        ]
        for (offset, kind) in kinds.enumerated() {
            live.apply(GatewayEvent(sessionID: "rt", seq: offset + 1, kind: kind), at: base.addingTimeInterval(Double(offset)))
        }

        let calls = [("ok", "echo hi"), ("bad", "false"), ("slow", "sleep 9")].map {
            RawToolCall(id: $0.0, name: "terminal", arguments: #"{"command":"\#($0.1)"}"#)
        }
        let stored = ChatTranscript(history: [
            RawMessage(rowID: 1, role: .user, content: "go"),
            RawMessage(rowID: 2, role: .assistant, content: "", toolCalls: calls),
            RawMessage(rowID: 3, role: .tool, content: #"{"output":"hi","exit_code":0}"#, toolCallID: "ok"),
            RawMessage(rowID: 4, role: .tool, content: #"{"output":"","exit_code":1}"#, toolCallID: "bad"),
        ])

        for display in [shown, hidden] {
            let fromStream = toolIDs(visibleRows(live.items, display))
            let fromHistory = toolIDs(visibleRows(stored.items, display))
            #expect(fromStream == fromHistory, "\(display)")
        }
        #expect(toolIDs(visibleRows(live.items, hidden)) == ["tool-bad"])
        #expect(toolIDs(visibleRows(stored.items, hidden)) == ["tool-bad"])
    }

    @Test("the switch is applied when the rows are read: the same presentation answers both ways without a rebuild")
    func appliedOnRead() {
        var presentation = RowPresentation()
        let items: [TranscriptItem] = [.user(UserMessage(id: "u", text: "go")), tool("a", .succeeded), tool("b", .running)]
        presentation.update(items: items, answered: [], requests: [], display: shown, pinsWindow: true, isRunning: true)
        #expect(toolIDs(presentation.rows(shown)) == ["a", "b"])
        #expect(toolIDs(presentation.rows(hidden)).isEmpty)
        #expect(presentation.entries(hidden).map(\.id) == ["u"])
        #expect(toolIDs(presentation.rows(shown)) == ["a", "b"], "and back")
    }

    // MARK: An open chat

    @Test("an open chat follows the switch at once, in the middle of a turn, with no event in between")
    func openChatFollowsTheSwitch() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"
        harness.emit(.messageStart(turnID: "t"), runtimeID: rt)
        harness.emit(.toolStart(ToolStart(toolID: "a", name: "terminal", context: "ls")), runtimeID: rt)
        let done = ToolCompletion(toolID: "a", name: "terminal", result: .object(["exit_code": .number(0)]))
        harness.emit(.toolComplete(done), runtimeID: rt)
        harness.emit(.toolStart(ToolStart(toolID: "b", name: "terminal", context: "sleep 9")), runtimeID: rt)
        #expect(await eventually { toolIDs(harness.model.rows).contains("tool-b") })

        let invalidated = Mutex(false)
        withObservationTracking {
            _ = harness.model.rows
            _ = harness.model.entries
            _ = harness.model.statusLabel
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        harness.preferences.showToolActivity = false
        #expect(invalidated.withLock { $0 }, "what the transcript view reads is invalidated by the switch itself")
        #expect(toolIDs(harness.model.rows).isEmpty, "the running call and the finished one are gone while the turn goes on")
        #expect(harness.model.showsStatusLine, "the turn is still shown as working")
        #expect(harness.model.statusLabel == "Working")

        harness.preferences.showToolActivity = true
        #expect(toolIDs(harness.model.rows) == ["tool-a", "tool-b"])
        #expect(!harness.model.showsStatusLine, "a call that runs narrates itself")
    }

    @Test("the status line names no tool while tool calls are hidden: not the one being prepared, not its progress")
    func statusLineNamesNoTool() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"
        harness.emit(.messageStart(turnID: "t"), runtimeID: rt)
        harness.emit(.toolGenerating(name: "terminal"), runtimeID: rt)
        #expect(await eventually { harness.model.transcript.statusText == "Running terminal…" })
        #expect(harness.model.statusLabel == "Running terminal…")
        harness.preferences.showToolActivity = false
        #expect(harness.model.statusLabel == "Working")
        harness.emit(.toolStart(ToolStart(toolID: "a", name: "terminal", context: "ls")), runtimeID: rt)
        harness.emit(.toolProgress(toolID: "a", message: "45%", percent: 45), runtimeID: rt)
        #expect(await eventually { harness.model.transcript.statusText == "45%" })
        #expect(harness.model.statusLabel == "Working")
        harness.preferences.showToolActivity = true
        #expect(harness.model.statusLabel == "45%")
    }

    @Test("the agent's kawaii spinner frames never reach the line; a named provider wait does")
    func spinnerFramesAreDropped() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"
        harness.emit(.messageStart(turnID: "t"), runtimeID: rt)
        harness.emit(.thinkingStatus(text: "(°ロ°) brainstorming..."), runtimeID: rt)
        #expect(await eventually { harness.model.transcript.statusText == "(°ロ°) brainstorming..." })
        #expect(harness.model.statusLabel == "Thinking")
        harness.emit(.thinkingStatus(text: "⏳ still waiting on the model — 30s"), runtimeID: rt)
        #expect(await eventually { harness.model.statusLabel == "⏳ still waiting on the model — 30s" })
    }

    // MARK: Words

    @Test("the words of the status line")
    func statusWords() {
        #expect(StatusLabel.text(nil, kind: .server, showsToolActivity: true) == "Thinking")
        #expect(StatusLabel.text("(◔_◔) mulling...", kind: .spinner, showsToolActivity: true) == "Thinking")
        #expect(StatusLabel.text("Running terminal…", kind: .tool, showsToolActivity: true) == "Running terminal…")
        #expect(StatusLabel.text("Running terminal…", kind: .tool, showsToolActivity: false) == "Working")
        #expect(StatusLabel.text(nil, kind: .server, showsToolActivity: false, toolRunning: true) == "Working")
        #expect(StatusLabel.text(nil, kind: .server, showsToolActivity: true, toolRunning: true) == "Thinking")
        #expect(StatusLabel.text("⚠ rate limited", kind: .wait, showsToolActivity: false) == "⚠ rate limited")
        #expect(StatusLabel.text("  Compacting…\n", kind: .server, showsToolActivity: false) == "Compacting…")
    }

    // MARK: The Chats list's live line

    @Test("the live line of a chat row names no tool while tool calls are hidden, and follows the switch at once")
    func liveLineOfAChatRow() {
        let preferences = Preferences(defaults: TestDefaults.make(prefix: "hermes.tests"))
        let tools = RunningTools(
            gateway: FakeGateway(), storedID: { _ in "stored1" }, showsToolActivity: { preferences.showToolActivity }
        )
        tools.receive(GatewayEvent(sessionID: "rt1", seq: 1, kind: .messageStart(turnID: "t")))
        tools.receive(GatewayEvent(
            sessionID: "rt1", seq: 2,
            kind: .toolStart(ToolStart(toolID: "c1", name: "terminal", args: .object(["command": .string("sleep 12")])))
        ))
        #expect(tools.status(forStored: "stored1")?.line == "Running sleep 12…")

        let invalidated = Mutex(false)
        withObservationTracking {
            _ = tools.status(forStored: "stored1")
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        preferences.showToolActivity = false
        #expect(invalidated.withLock { $0 })
        #expect(tools.status(forStored: "stored1") == .working)
        #expect(tools.status(forStored: "stored1")?.line == "Working…")

        tools.receive(GatewayEvent(sessionID: "rt1", seq: 3, kind: .messageDelta(text: "Done", segment: nil, turnID: "t")))
        #expect(tools.status(forStored: "stored1") == .writing, "the other steps are not touched")
        preferences.showToolActivity = true
        #expect(tools.status(forStored: "stored1") == .writing)
    }
}

/// Settings → Chat → Working Indicator.
@MainActor
@Suite("Working indicator")
struct WorkingIndicatorTests {
    @Test("the choice is kept per device and starts on the CLI's default, kaomoji")
    func persisted() {
        let defaults = TestDefaults.make(prefix: "hermes.tests")
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.workingIndicator == .kaomoji)
        preferences.workingIndicator = .emoji
        #expect(Preferences(defaults: defaults).workingIndicator == .emoji)
        defaults.set("rainbow", forKey: "preferences.workingIndicator")
        #expect(Preferences(defaults: defaults).workingIndicator == .kaomoji, "an unknown value falls back to the default")
    }

    @Test("the styles are the CLI's four plus Off, with the TUI's frames")
    func styles() {
        #expect(WorkingIndicatorStyle.allCases.map(\.rawValue) == ["kaomoji", "emoji", "unicode", "ascii", "off"])
        #expect(WorkingIndicatorStyle.kaomoji.frames.count == 15)
        #expect(WorkingIndicatorStyle.emoji.frames == ["⚕️", "🌀", "🤔", "✨", "🍵", "🔮"])
        #expect(WorkingIndicatorStyle.ascii.frames == ["|", "/", "-", "\\"])
        #expect(WorkingIndicatorStyle.unicode.frames.count == 10)
        #expect(WorkingIndicatorStyle.off.frames.isEmpty)
        for style in WorkingIndicatorStyle.allCases where style != .off {
            #expect(Set(style.frames).count == style.frames.count, "\(style) has a frame twice")
        }
    }

    @Test("the frame is a function of the time: it walks the table in order, wraps, and moves only after an interval")
    func frames() {
        let style = WorkingIndicatorStyle.ascii
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let walked = (0..<8).map { style.frame(at: start.addingTimeInterval(Double($0) * style.interval + 0.001)) }
        #expect(Set(walked) == Set(style.frames))
        #expect(walked[0] == walked[4], "four frames, so the fifth is the first again")
        #expect(style.frame(at: start.addingTimeInterval(0.001)) == style.frame(at: start.addingTimeInterval(style.interval * 0.9)))
        #expect(WorkingIndicatorStyle.off.frame(at: start).isEmpty)
        #expect(!WorkingIndicatorStyle.kaomoji.frame(at: Date(timeIntervalSinceReferenceDate: -5)).isEmpty, "also before 2001")
    }

    @Test("the status item carries the style, so a changed choice reconfigures the cell")
    func itemCarriesTheStyle() {
        let one = TranscriptCellItem.items(
            entries: [], presentation: RowPresentation(), answeringIDs: [], retryID: nil, canRewind: false,
            status: TranscriptStatus(text: "Thinking", startedAt: nil, indicator: .kaomoji)
        )
        let other = TranscriptCellItem.items(
            entries: [], presentation: RowPresentation(), answeringIDs: [], retryID: nil, canRewind: false,
            status: TranscriptStatus(text: "Thinking", startedAt: nil, indicator: .emoji)
        )
        #expect(one != other)
    }

    @Test("a running chat reads the choice from the preferences, and an open chat follows a change")
    func openChatFollowsTheChoice() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.workingIndicator == .kaomoji)
        let invalidated = Mutex(false)
        withObservationTracking { _ = harness.model.workingIndicator } onChange: { invalidated.withLock { $0 = true } }
        harness.preferences.workingIndicator = .unicode
        #expect(invalidated.withLock { $0 })
        #expect(harness.model.workingIndicator == .unicode)
    }
}
