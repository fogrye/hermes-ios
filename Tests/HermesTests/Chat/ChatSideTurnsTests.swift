// swiftlint:disable line_length - test rows spell out whole events

import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

@MainActor
@Suite("Chat side turns: Ask Aside, Run in Background, goal")
struct ChatSideTurnsTests {
    private func harness(running: Bool = false, configure: @escaping (FakeGateway) -> Void = { _ in }) async -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = running }
            configure(gateway)
        }
        await harness.start()
        return harness
    }

    private func goal(_ status: SessionGoal.Status = .active, turns: Int = 1) -> SessionControl {
        SessionControl(goal: SessionGoal(title: "Ship it", status: status, turnsUsed: turns, maxTurns: 20), revision: "r\(turns)")
    }

    // MARK: Routing

    @Test("a typed /btw while a turn runs asks aside: nothing is steered, queued or sent, and the turn keeps running")
    func typedAsideMidTurn() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "/btw what was that file?"
        h.model.send()
        #expect(await h.waitForCall("askAside(rt-s1,what was that file?)"))
        #expect(!h.gateway.calls.contains { $0.hasPrefix("steer(") || $0.hasPrefix("submit(") })
        #expect(h.model.controls.queue.isEmpty)
        #expect(h.model.transcript.userTexts == ["List two fruits"], "a side question is not a user turn")
        #expect(h.model.isRunning, "the main turn keeps running")
    }

    @Test("a typed /bg while a turn runs starts a background task")
    func typedBackgroundMidTurn() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "/bg summarise the repo"
        h.model.send()
        #expect(await h.waitForCall("runInBackground(rt-s1,summarise the repo)"))
        #expect(await eventually { h.sentMessages.ids == ["s1"] }, "a side task is a message sent from this phone")
        #expect(h.model.controls.side.tasks.first?.kind == .background)
    }

    @Test("typed /btw and /bg start side tasks, with a usage hint when empty; they work while idle too")
    func typedCommands() async {
        let h = await harness()
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/btw")!)
        #expect(h.model.controls.notice == "Usage: /btw <question>")
        await h.model.runCommand(SlashCommandLine("/btw which file?")!)
        #expect(await h.waitForCall("askAside(rt-s1,which file?)"))
        await h.model.runCommand(SlashCommandLine("/background crunch")!)
        #expect(await h.waitForCall("runInBackground(rt-s1,crunch)"))
        #expect(h.model.controls.side.tasks.map(\.kind) == [.aside, .background])
    }

    // MARK: Cards

    @Test("the answer lands in its card, which sits under the item it was asked at, not in the main turn")
    func answerLands() async throws {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "/btw which file?"
        h.model.send()
        #expect(await eventually { h.model.controls.side.tasks.first?.taskID == "btw_1" })
        #expect(h.model.sideCardCount == 0, "a task that still runs is in the strip, not a card")
        let before = h.model.transcript.items.count

        h.emit(.sideComplete(SideCompletion(kind: .aside, taskID: "btw_1", question: "which file?", text: "src/main.ts")), runtimeID: "rt-s1")
        #expect(await eventually { h.model.controls.side.tasks.first?.status == .done })
        #expect(h.model.controls.side.tasks.first?.text == "src/main.ts")
        #expect(h.model.transcript.items.count == before, "the transcript's own items are untouched")
        #expect(h.model.isRunning)
        let sideRows = h.model.rows.filter { if case .side = $0 { true } else { false } }
        #expect(sideRows.count == 1)
        #expect(h.model.sideCardCount == 1, "the view badges the jump button when a card arrives out of sight")
        let index = try #require(h.model.rows.firstIndex { if case .side = $0 { true } else { false } })
        #expect(index > 0, "after the conversation, under the item it was asked at")
    }

    @Test("a failed RPC fails the card, which can be tried again")
    func rpcFailure() async {
        let h = await harness { $0.chat.update { $0.sideFailure = GatewayError.rpc(code: 4012, message: "text required") } }
        defer { h.stop() }
        h.model.startSideTask(.aside, text: "hm?")
        #expect(await eventually { h.model.controls.side.tasks.first?.status == .failed("text required") })
        h.gateway.chat.update { $0.sideFailure = nil }
        let id = h.model.controls.side.tasks[0].id
        h.model.retrySideTask(id: id)
        #expect(await eventually { h.model.controls.side.tasks.first?.taskID != nil })
        #expect(h.model.controls.side.tasks.count == 1)
    }

    @Test("stopping the wait drops the card; the late result is ignored")
    func stopWaiting() async {
        let h = await harness()
        defer { h.stop() }
        h.model.startSideTask(.background, text: "slow job")
        #expect(await eventually { h.model.controls.side.tasks.first?.taskID == "btw_1" })
        h.model.dismissSideTask(id: h.model.controls.side.tasks[0].id)
        h.emit(.sideComplete(SideCompletion(kind: .background, taskID: "btw_1", text: "late")), runtimeID: "rt-s1")
        for _ in 0..<5 { await drainMainActor() }
        #expect(h.model.controls.side.tasks.isEmpty)
    }

    // MARK: Goal

    @Test("the goal is read when the chat attaches and follows session.control.update")
    func goalFollowsServer() async {
        let h = await harness { $0.chat.update { $0.control = SessionControl(goal: SessionGoal(title: "Ship it", status: .active)) } }
        defer { h.stop() }
        #expect(await eventually { h.model.controls.goal?.title == "Ship it" })
        h.emit(.sessionControl(goal(.active, turns: 3)), runtimeID: "rt-s1")
        #expect(await eventually { h.model.controls.goal?.turnsUsed == 3 })
        h.emit(.sessionControl(SessionControl(goal: nil)), runtimeID: "rt-s1")
        #expect(await eventually { h.model.controls.goal == nil })
    }

    @Test("/goal words: show, pause, resume, clear are the phone's; text goes to the server")
    func goalWords() {
        #expect(ChatViewModel.goalAction(for: "") == .show)
        #expect(ChatViewModel.goalAction(for: " Status ") == .show)
        #expect(ChatViewModel.goalAction(for: "pause") == .act(.pause))
        #expect(ChatViewModel.goalAction(for: "RESUME") == .act(.resume))
        #expect(ChatViewModel.goalAction(for: "clear") == .act(.clear))
        #expect(ChatViewModel.goalAction(for: "ship the release") == nil)
        #expect(ChatViewModel.goalAction(for: "gate add make test") == nil)
    }

    @Test("/goal <text> sets it on the server, sends the kickoff and shows the goal")
    func setGoal() async {
        let h = await harness { gateway in
            gateway.chat.update {
                $0.slashOutcome = .send(message: "ship it", notice: "Goal set")
                $0.control = SessionControl(goal: SessionGoal(title: "ship it", status: .active))
            }
        }
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/goal ship it")!)
        #expect(await h.waitForCall("submit(rt-s1,ship it)"))
        #expect(await eventually { h.model.controls.goal?.title == "ship it" })
    }

    @Test("a goal kickoff during a turn waits in the queue instead of stopping the turn")
    func kickoffQueues() async {
        let h = await harness(running: true) { $0.chat.update { $0.slashOutcome = .send(message: "ship it", notice: nil) } }
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/goal ship it")!)
        #expect(h.model.controls.queue.map(\.text) == ["ship it"])
        #expect(!h.gateway.calls.contains { $0.hasPrefix("steer(") })
    }

    @Test("/goal with no text opens the sheet; pause and clear call session.control and update the goal")
    func goalActions() async {
        let h = await harness { $0.chat.update { $0.control = SessionControl(goal: SessionGoal(title: "Ship it", status: .active)) } }
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/goal")!)
        #expect(h.model.controls.showsGoal)

        h.gateway.chat.update { $0.goalResult = ControlActionResult(control: SessionControl(goal: SessionGoal(title: "Ship it", status: .paused))) }
        await h.model.runCommand(SlashCommandLine("/goal pause")!)
        #expect(h.gateway.calls.contains("controlGoal(rt-s1,goal.pause)"))
        #expect(h.model.controls.goal?.status == .paused)

        h.gateway.chat.update { $0.goalResult = ControlActionResult(control: SessionControl(goal: nil)) }
        await h.model.performGoal(.clear)
        #expect(h.model.controls.goal == nil)
    }

    @Test("resuming hands back the continuation prompt, which is sent now")
    func resumeSends() async {
        let h = await harness { gateway in
            gateway.chat.update {
                $0.goalResult = ControlActionResult(control: SessionControl(goal: SessionGoal(title: "G", status: .active)), message: "Continue toward goal")
            }
        }
        defer { h.stop() }
        await h.model.performGoal(.resume)
        #expect(await h.waitForCall("submit(rt-s1,Continue toward goal)"))
    }
}
// swiftlint:enable line_length
