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
}
