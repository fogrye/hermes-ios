import XCTest

/// Settings → Agents → the default agent's page, against the read-only test dashboard.
@MainActor
final class AgentPageUITests: LiveUITestCase {
    func testOpeningHermesAgentPageFromSettings() throws {
        try launchOnTestServer()
        XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 20), "chat list missing (login screen or slow load?)")

        app.selectTab("settings")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))

        if app.element("settings.agents").waitForExistence(timeout: 10) { app.element("settings.agents").tap() }
        let row = app.element("agent.row.default")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "Hermes (Default) missing from Settings → Agents")
        XCTAssertTrue(row.label.contains("Hermes (Default)"), "the default agent is listed as Hermes (Default): \(row.label)")
        row.tap()

        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10), "agent page did not open")
        XCTAssertTrue(app.element("agent.title").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("agent.model").waitForExistence(timeout: 5), "Model row missing")
        XCTAssertTrue(app.element("agent.instructions").exists, "Instructions row missing")
        XCTAssertTrue(app.element("agent.skills").exists, "Skills row missing")
        // The form renders lazily: scroll until the lower sections exist.
        for _ in 0..<6 where !app.element("agent.pinned").exists { app.swipeUp() }
        XCTAssertTrue(app.element("agent.tools").exists, "Tools row missing")
        XCTAssertTrue(app.element("agent.pinned").exists, "In Bots section missing")
        // The default agent can never be deleted.
        XCTAssertFalse(app.element("agent.delete").exists, "the default agent must not offer Delete")
    }
}
