import XCTest

/// The delegate-agent card: spawned, mid-run, settled with a failed agent, and a second delegation that folds. The prompts are
/// the mock provider's `spawnagents` scenarios (scripts/mock/mock_provider.py): four children, one fast, one slow through
/// a few tools, one that fails, one that runs for 40 s; then two fast ones.
@MainActor
final class SubagentAuditTests: AuditCase {
    private func rows(_ prefix: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier == 'chat.agent' AND label BEGINSWITH %@", prefix))
    }

    func testSubagentCards() throws {
        launch()
        startNewChat()
        send("spawnagents please")
        XCTAssertTrue(element("chat.agents.header").waitForExistence(timeout: 90), "the delegation card did not appear")
        dragKeyboardAway()
        snap("subagents-spawned")
        XCTAssertTrue(rows("Done:").firstMatch.waitForExistence(timeout: 90), "no agent completed")
        snap("subagents-midrun")
        let settled = app.buttons.matching(NSPredicate(format: "identifier == 'chat.agents.header' AND label BEGINSWITH 'Ran'")).firstMatch
        XCTAssertTrue(settled.waitForExistence(timeout: 120), "the agents did not settle")
        pause(1.0)
        snap("subagents-settled")
        rotate(landscape: true)
        snap("subagents-settled")
        rotate(landscape: false)
        waitForReply(timeout: 120)
        send("spawnagents calm")
        XCTAssertTrue(element("chat.agents.fold").waitForExistence(timeout: 120), "the second card did not fold")
        dragKeyboardAway()
        pause(1.0)
        snap("subagents-folded")
    }

    /// The detail sheet: the running CLI and TUI agent (steered, then stopped), the failed one, the completed README one.
    func testSubagentDetailSheet() throws {
        launch()
        startNewChat()
        send("spawnagents held")
        XCTAssertTrue(element("chat.agents.header").waitForExistence(timeout: 90), "the delegation card did not appear")
        dragKeyboardAway()

        // The agent that runs until it is stopped, however long the shots before that take.
        let slow = rows("Running: Check the CLI and the TUI").firstMatch
        XCTAssertTrue(slow.waitForExistence(timeout: 90), "the CLI and TUI agent never ran")
        tap(slow, "the CLI and TUI row")
        XCTAssertTrue(element("agent.detail").waitForExistence(timeout: 10), "the detail sheet did not open")
        XCTAssertTrue(element("agent.stop").exists && element("agent.steer.field").exists, "Steer and Stop are missing on a running agent")
        snap("agent-running")
        rotate(landscape: true)
        snap("agent-landscape")
        rotate(landscape: false)

        type("Look at the TUI first", into: element("agent.steer.field"), "the steer field")
        element("agent.steer.send").tap()
        XCTAssertTrue(element("agent.message").waitForExistence(timeout: 15), "the steer got no answer")
        snap("agent-steered")

        element("agent.stop").tap()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 30) { self.element("agent.status").label.contains("Stopped") },
            "the sheet never read Stopped"
        )
        XCTAssertFalse(element("agent.stop").exists, "Stop stays on a stopped agent")
        XCTAssertFalse(element("agent.result").exists, "a stopped agent shows no result block")
        snap("agent-stopped-sheet")
        element("agent.done").tap()
        pause(1.0)
        XCTAssertTrue(rows("Stopped: Check the CLI and the TUI").firstMatch.waitForExistence(timeout: 10), "the row never read Stopped")
        snap("agent-stopped-card")

        // The failed agent and the completed one.
        let failed = rows("Failed:").firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 90), "no agent failed")
        tap(failed, "the failed row")
        XCTAssertTrue(element("agent.result").waitForExistence(timeout: 10))
        XCTAssertFalse(element("agent.stop").exists || element("agent.steer.field").exists, "a failed agent has Steer or Stop")
        snap("agent-failed")
        element("agent.done").tap()
        pause(1.0)
        let done = rows("Done: Summarise the README").firstMatch
        tap(done, "the completed README row")
        XCTAssertTrue(element("agent.result").waitForExistence(timeout: 10))
        snap("agent-completed")
        element("agent.done").tap()
    }

    /// The prompt.queue agent mid-run: done tools with checks, its thinking, the tool running now with the blue ring.
    func testSubagentToolLines() throws {
        launch()
        startNewChat()
        send("spawnagents please")
        XCTAssertTrue(element("chat.agents.header").waitForExistence(timeout: 90), "the delegation card did not appear")
        dragKeyboardAway()
        let queue = rows("Running: Find prompt.queue").firstMatch
        XCTAssertTrue(queue.waitForExistence(timeout: 90), "the prompt.queue agent never ran")
        tap(queue, "the prompt.queue row")
        XCTAssertTrue(element("agent.activity").waitForExistence(timeout: 10))
        pause(7)
        snap("agent-tools")
        element("agent.done").tap()
    }

    /// The parent's turn has ended and agents still run: the header says so, the composer is idle (no Stop), the card has no pill.
    func testSubagentHeaderAfterTurn() throws {
        launch()
        startNewChat()
        send("spawnagents please")
        XCTAssertTrue(element("chat.agents.header").waitForExistence(timeout: 90), "the delegation card did not appear")
        let state = element("chat.header.state")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 60) { state.exists && state.label.contains("agents working") },
            "the header never said agents are working"
        )
        dragKeyboardAway()
        XCTAssertFalse(element("composer.stop").exists, "Stop shows while only agents run")
        XCTAssertTrue(element("composer.dictate").exists, "the composer is not idle")
        XCTAssertFalse(element("chat.status").exists, "a status pill is still there")
        snap("agents-header")
    }
}
