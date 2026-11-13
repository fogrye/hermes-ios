import XCTest

/// Settings and every screen under it, the agent page, the new agent sheet.
@MainActor
final class SettingsAuditTests: AuditCase {
    private func openSettings() {
        launch()
        openTab("settings")
        XCTAssertTrue(element("settings.showReasoning").waitForExistence(timeout: 20), "Settings did not appear")
        pause(1.5)
    }

    func testSettings() throws {
        expect("settings", "settings-2", "settings-3", "settings-bottom")
        openSettings()
        inBothOrientations {
            scrollToTop()
            snap("settings")
            app.swipeUp()
            snap("settings-2")
            app.swipeUp()
            snap("settings-3")
            scrollToEnd()
            snap("settings-bottom")
            checkClearsTabBar(rowPrefix: "settings.signOut", "Settings end")
            scrollToTop()
        }
    }

    func testAgentPage() throws {
        expect("agent-page", "agent-page-2", "agent-new-sheet", "agent-new-keyboard")
        openSettings()
        inBothOrientations {
            scrollToTop()
            let agent = app.elements(withIdentifierPrefix: "agent.row.").firstMatch
            tap(agent, "an agent row")
            XCTAssertTrue(element("agent.page").waitForExistence(timeout: 10), "the agent page did not open")
            pause(1.5)
            snap("agent-page")
            app.swipeUp()
            pause(0.8)
            snap("agent-page-2")
            popToRoot("settings.showReasoning")

            scrollToTop()
            tap(element("agents.new"), "the new agent row")
            XCTAssertTrue(element("newAgent.sheet").waitForExistence(timeout: 10), "the new agent sheet did not open")
            snap("agent-new-sheet")
            let title = element("newAgent.title")
            if tapIfPresent(title, timeout: 3) {
                pause(1.0)
                snap("agent-new-keyboard")
            } else {
                snap("agent-new-keyboard")
            }
            closeSheet()
        }
    }

    func testSettingsSubscreens() throws {
        expect("settings-working-indicator", "settings-edit-models", "settings-files", "settings-busy-send-menu", "settings-links-menu")
        openSettings()
        inBothOrientations {
            scrollToTop()
            reveal("settings.workingIndicator")
            tap(element("settings.workingIndicator"), "the working indicator row")
            pause(1.5)
            snap("settings-working-indicator")
            popToRoot("settings.showReasoning")

            reveal("settings.editModels")
            tap(element("settings.editModels"), "the edit models row")
            pause(2.0)
            snap("settings-edit-models")
            popToRoot("settings.showReasoning")

            reveal("settings.files")
            tap(element("settings.files"), "the files row")
            XCTAssertTrue(element("files.sheet").waitForExistence(timeout: 10), "the files sheet did not open")
            pause(2.0)
            snap("settings-files")
            closeSheet()

            reveal("settings.busySend")
            tap(element("settings.busySend"), "the send while working picker")
            snap("settings-busy-send-menu")
            tapAway()

            reveal("settings.linksOpenIn")
            tap(element("settings.linksOpenIn"), "the links picker")
            snap("settings-links-menu")
            tapAway()
        }
    }

    /// Scrolls the Settings form until `identifier` is on screen.
    private func reveal(_ identifier: String) {
        scrollToTop()
        for _ in 0..<8 where !(element(identifier).exists && element(identifier).isHittable) { app.swipeUp() }
        pause(0.5)
    }
}
