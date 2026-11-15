import XCTest

/// Walks the navigation flows of the restyle (push/back by button and edge swipe, sheets, tab switches mid-push, New chat
/// from the agent page in Settings and Bots, popping to the root by re-tapping the tab, rotation on a pushed screen) and
/// asserts where it is at each step. Findings go to the defects file; every step is shot as `nav-<n>-<step>`.
@MainActor
final class NavHuntAuditTests: AuditCase {
    private var stepNumber = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
    }

    /// Shoots the screen, then asserts `identifier` shows (and the tab bar is as `tabBar` says).
    private func at(_ step: String, _ identifier: String, tabBar: Bool? = nil, timeout: TimeInterval = 6) {
        stepNumber += 1
        let found = element(identifier).waitForExistence(timeout: timeout)
        snap("nav-\(String(format: "%02d", stepNumber))-\(step)")
        if !found {
            defect("\(step): expected \(identifier), not on screen")
            XCTFail("\(step): expected \(identifier)")
        }
        if let tabBar {
            let shows = app.tabBars.firstMatch.exists && app.tabBars.firstMatch.isHittable
            if shows != tabBar {
                defect("\(step): tab bar \(shows ? "shown" : "hidden"), expected \(tabBar ? "shown" : "hidden")")
                XCTFail("\(step): tab bar")
            }
        }
    }

    private func at(title: String, _ step: String, tabBar: Bool? = nil) {
        stepNumber += 1
        let found = app.navigationBars[title].waitForExistence(timeout: 6)
        snap("nav-\(String(format: "%02d", stepNumber))-\(step)")
        if !found {
            defect("\(step): expected nav title \(title)")
            XCTFail("\(step): expected nav title \(title)")
        }
        if let tabBar, (app.tabBars.firstMatch.exists && app.tabBars.firstMatch.isHittable) != tabBar {
            defect("\(step): tab bar visibility wrong (expected \(tabBar))")
            XCTFail("\(step): tab bar")
        }
    }

    private func back() {
        var button = app.buttons["BackButton"].firstMatch
        if !button.exists { button = app.navigationBars.buttons.element(boundBy: 0) }
        XCTAssertTrue(button.exists, "no back button")
        if button.exists { button.tap() }
        pause(1.0)
    }

    private func edgeBack() {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        pause(1.2)
    }

    private func reveal(_ identifier: String) {
        for _ in 0..<12 where !(element(identifier).exists && element(identifier).isHittable) { scroll(up: true, fast: false) }
        pause(0.4)
    }

    private func revealUp(_ identifier: String) {
        for _ in 0..<12 where !(element(identifier).exists && element(identifier).isHittable) { scroll(up: false, fast: false) }
    }

    private func openSettingsAgent() {
        openTab("settings")
        at(title: "Settings", "settings-root", tabBar: true)
        reveal("settings.agents")
        tap(element("settings.agents"), "the Agents row")
        at(title: "Agents", "agents-list", tabBar: true)
        tap(element("agent.row.default"), "the default agent row")
        snap("nav-probe-1s")
        pause(3)
        snap("nav-probe-4s")
        print("PROBE bars: \(app.navigationBars.allElementsBoundByIndex.map { $0.identifier }) agent.page=\(element("agent.page").exists)")
        at("agent-page-from-settings", "agent.page", tabBar: true)
    }

    private func closeIfOpen(_ identifier: String) {
        if element(identifier).exists { closeSheet() }
    }

    // swiftlint:disable:next function_body_length
    func testNavHunt() throws {
        launch()
        // 1. Settings -> Agents -> agent, back by button and by edge swipe.
        openSettingsAgent()
        back()
        at(title: "Agents", "back-to-agents", tabBar: true)
        tap(element("agent.row.default"), "the default agent row")
        at("agent-page-again", "agent.page")
        edgeBack()
        at(title: "Agents", "edge-back-to-agents", tabBar: true)
        edgeBack()
        at(title: "Settings", "edge-back-to-settings", tabBar: true)
        // 2. New chat and Bot Chat from the agent page in the Settings tab.
        reveal("settings.agents")
        tap(element("settings.agents"), "Agents")
        tap(element("agent.row.default"), "agent row")
        revealUp("agent.newChat")
        tap(element("agent.newChat"), "New chat")
        at("settings-new-chat", "composer.text")
        pause(2.5)
        snap("nav-settled-new-chat")
        back()
        pause(1.5)
        at("settings-new-chat-back", "agent.page")
        tap(element("agent.botChat"), "Bot Chat")
        at("settings-bot-chat", "composer.text")
        edgeBack()
        at("settings-bot-chat-edge-back", "agent.page")
        // 3. Sub-pages: Skills, Tools, Instructions, Memory (button and edge back).
        for (row, landing) in [("agent.skills", "agent.skills.list"), ("agent.tools", "agent.tools.list"),
                               ("agent.instructions", "instructions.editor"), ("agent.memory", "memory.view")] {
            reveal(row)
            tap(element(row), row)
            at("sub-\(row)", landing)
            // The instructions editor has Cancel/Save in place of Back (and no edge swipe, by design).
            if row == "agent.instructions" { tap(element("instructions.cancel"), "Cancel") } else { edgeBack() }
            at("sub-\(row)-back", "agent.page", tabBar: true)
        }
        // 4. Edit Details sheet (Cancel, swipe-down, reopen) and Duplicate.
        revealUp("agent.options")
        for dismissal in ["cancel", "swipe"] {
            tap(element("agent.options"), "the options button")
            tap(element("agent.editDetails"), "Edit Details")
            at("details-\(dismissal)", "agent.details.cancel")
            if dismissal == "cancel" { tap(element("agent.details.cancel"), "Cancel") } else { swipeSheetDown() }
            at("details-\(dismissal)-closed", "agent.page", tabBar: true)
            if element("agent.details.cancel").exists { defect("details sheet still open after \(dismissal)") }
        }
        tap(element("agent.options"), "the options button")
        tap(app.buttons["Duplicate Agent"], "Duplicate Agent")
        at("duplicate-sheet", "newAgent.sheet")
        closeSheet()
        at("duplicate-closed", "agent.page", tabBar: true)
        // 5. Model picker from the agent page: Done.
        reveal("agent.model")
        tap(element("agent.model"), "model row")
        at("model-picker", "model.picker")
        tap(element("model.done"), "model Done")
        at("model-picker-closed", "agent.page", tabBar: true)
        // 6. Mid-push tab switch and back; then deep push and pop to root by re-tapping the tab.
        openTab("bots")
        at("bots-tab", "bots.list", tabBar: true)
        openTab("settings")
        at("settings-kept-stack", "agent.page", tabBar: true)
        reveal("agent.skills")
        tap(element("agent.skills"), "Skills")
        at("deep-skills", "agent.skills.list")
        tabButton("settings").tap()
        pause(1.2)
        at(title: "Settings", "retap-pops-to-settings-root", tabBar: true)
        // 7. Bots tab: toolbar pair, agent page, New chat in the Bots stack.
        openTab("bots")
        if element("bots.new.room").exists {
            tap(element("bots.new.room"), "new group chat")
            at("new-room-sheet", "newRoom.sheet")
            tap(element("newRoom.cancel"), "room Cancel")
            at("new-room-closed", "bots.list", tabBar: true)
        } else { defect("bots.new.room button is absent") }
        tap(element("bots.new.agent").exists ? element("bots.new.agent") : element("bots.new"), "new agent")
        at("new-agent-sheet", "newAgent.sheet")
        swipeSheetDown()
        at("new-agent-swipe-closed", "bots.list", tabBar: true)
        let row = element("bot.row.default")
        row.press(forDuration: 1.2)
        tap(app.buttons["Agent Settings"], "Agent Settings")
        at("bots-agent-page", "agent.page", tabBar: true)
        tap(element("agent.newChat"), "New chat (bots)")
        at("bots-new-chat", "composer.text")
        edgeBack()
        at("bots-new-chat-back", "agent.page")
        // 8. Landscape on a pushed screen, pop, rotate back.
        rotate(landscape: true)
        at("landscape-agent-page", "agent.page")
        tap(element("agent.skills").exists ? element("agent.skills") : element("agent.tools"), "a sub-page (landscape)")
        stepNumber += 1
        snap("nav-\(stepNumber)-landscape-subpage")
        back()
        at("landscape-back", "agent.page")
        rotate(landscape: false)
        at("portrait-again", "agent.page", tabBar: true)
        back()
        at("bots-root-end", "bots.list", tabBar: true)
        // 9. Schedules: segmented control and detail.
        openTab("scheduled")
        snap("nav-sched-root")
        for status in ["paused", "completed", "active"] {
            let seg = element("cron.row.status.\(status)")
            if seg.exists { seg.tap(); pause(0.7); snap("nav-sched-\(status)") } else { defect("schedules segment \(status) missing") }
        }
        let crashes = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory())) ?? []
        _ = crashes
    }

    /// How many Back taps from a chat opened by the agent page's New chat / Bot Chat to the agent page (expected: one).
    private func depthFromAgentPage(_ button: String, _ tag: String) {
        revealUp(button)
        tap(element(button), button)
        pause(4)
        stepNumber += 1
        snap("nav-depth-\(tag)-open")
        var presses = 0
        while !element("agent.page").exists, presses < 4 {
            back()
            pause(2)
            presses += 1
            stepNumber += 1
            snap("nav-depth-\(tag)-back\(presses)")
        }
        if presses != 1 { defect("\(tag): \(presses) Back taps to reach the agent page, expected 1") }
        XCTAssertEqual(presses, 1, "\(tag): Back taps to reach the agent page")
    }

    func testNewChatDepth() {
        launch()
        openSettingsAgent()
        depthFromAgentPage("agent.newChat", "settings-new")
        depthFromAgentPage("agent.botChat", "settings-bot")
        openTab("bots")
        popToRoot("bots.list")
        element("bot.row.default").press(forDuration: 1.2)
        tap(app.buttons["Agent Settings"], "Agent Settings")
        at("bots-agent", "agent.page")
        depthFromAgentPage("agent.newChat", "bots-new")
        depthFromAgentPage("agent.botChat", "bots-bot")
    }

    private func swipeSheetDown() {
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        pause(1.0)
    }
}
