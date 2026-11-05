import XCTest

/// The whole agent lifecycle against an ISOLATED dashboard (it creates, edits and deletes agents): New Agent sheet →
/// Bot Chat → Bots long-press → agent page (model, reasoning, skill, tool, instructions, look, rename) → Duplicate →
/// New Chat with… → badge in the merged list → delete.
///
/// Never run this against a dashboard whose data matters: it only runs when `HERMES_UITEST_MUTATE=1` is set
/// (`TEST_RUNNER_HERMES_UITEST_MUTATE=1` with xcodebuild). Screenshots of each step go to `HERMES_UITEST_SCREENS`
/// (default `/tmp/hermes-ios/screens`) as `agents-ui-NN-<step>.png`.
@MainActor
final class AgentFlowUITests: XCTestCase {
    private var app = XCUIApplication()
    private var shots = 0
    private let screens = ProcessInfo.processInfo.environment["HERMES_UITEST_SCREENS"] ?? "/tmp/hermes-ios/screens"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try UITestSupport.requireLiveDashboard()
        guard ProcessInfo.processInfo.environment["HERMES_UITEST_MUTATE"] == "1" else {
            throw XCTSkip("Creates and deletes agents: set HERMES_UITEST_MUTATE=1 and point it at an isolated dashboard.")
        }
    }

    private func shot(_ name: String) {
        shots += 1
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? FileManager.default.createDirectory(atPath: screens, withIntermediateDirectories: true)
        let path = String(format: "%@/agents-ui-%02d-%@.png", screens, shots, name)
        try? png.write(to: URL(fileURLWithPath: path))
    }

    /// Scrolls the frontmost list until `element` is on screen.
    private func reveal(_ element: XCUIElement, maxSwipes: Int = 8) {
        var swipes = 0
        while !(element.exists && element.isHittable), swipes < maxSwipes {
            app.swipeUp()
            swipes += 1
        }
    }

    private func tapElement(_ id: String, wait: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.element(id)
        reveal(element)
        XCTAssertTrue(element.waitForExistence(timeout: wait), "\(id) missing", file: file, line: line)
        element.tap()
    }

    /// Switches a row's Toggle: a tap on the row's label does not, so tap where the switch is.
    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func replaceText(in field: XCUIElement, with text: String) {
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: max(current.count, 24) + 2))
        field.typeText(text)
    }

    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists { back.tap() }
    }

    /// Selects a tab; a scrolled list minimizes the tab bar, so scroll back up first when the tab is not there.
    private func openTab(_ name: String) {
        _ = app.tab(name).waitForExistence(timeout: 15)
        for _ in 0..<4 where !app.tab(name).exists { app.swipeDown() }
        app.selectTab(name)
    }

    /// Deletes agents from Settings → Agents → their page. A handle that is not listed is skipped unless `required`.
    private func deleteAgents(_ handles: [String], required: Bool) {
        for handle in handles {
            openTab("settings")
            let row = app.element("agent.row.\(handle)")
            if !row.waitForExistence(timeout: required ? 15 : 4) {
                XCTAssertFalse(required, "\(handle) is not listed")
                continue
            }
            reveal(row)
            row.tap()
            tapElement("agent.delete")
            tapElement("agent.delete.confirm")
            XCTAssertTrue(
                UITestSupport.waitUntil(timeout: 20) { !self.app.element("agent.page").exists }, "\(handle) page did not close"
            )
            XCTAssertTrue(
                UITestSupport.waitUntil(timeout: 20) { !self.app.element("agent.row.\(handle)").exists }, "\(handle) still listed"
            )
        }
    }

    // swiftlint:disable:next function_body_length
    func testAgentLifecycle() throws {
        app = UITestSupport.launchOnTestServer()

        // MARK: Create "scout" from Settings
        deleteAgents(["scout-2", "scout"], required: false)  // leftovers of an earlier run
        openTab("settings")
        tapElement("agents.new")
        XCTAssertTrue(app.element("newAgent.sheet").waitForExistence(timeout: 10))
        shot("new-agent-empty")
        let title = app.element("newAgent.title")
        title.tap()
        title.typeText("Scout")
        let handle = app.element("newAgent.handle")
        XCTAssertEqual(handle.value as? String, "scout", "the handle follows the title")
        app.element("newAgent.description").tap()
        app.element("newAgent.description").typeText("Finds things")
        tapElement("newAgent.color.#0090FF")
        let advanced = app.buttons["Advanced options"]
        reveal(advanced)
        advanced.tap()
        let instructions = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'newAgent.instructions' OR placeholderValue == 'How should it behave?'")
        ).firstMatch
        shot("new-agent-advanced")
        reveal(instructions)
        XCTAssertTrue(instructions.waitForExistence(timeout: 5), "instructions field missing: \(app.debugDescription)")
        instructions.tap()
        instructions.typeText("You are a careful researcher.")
        shot("new-agent-filled")

        // A reserved handle is refused before anything is sent.
        let reserved = app.element("newAgent.handle")
        reveal(reserved)
        replaceText(in: reserved, with: "root")
        XCTAssertTrue(app.element("newAgent.handleProblem").waitForExistence(timeout: 3), "reserved handle message missing")
        XCTAssertFalse(app.buttons["newAgent.create"].isEnabled)
        shot("new-agent-reserved")
        replaceText(in: reserved, with: "scout")
        let create = app.buttons["newAgent.create"]
        XCTAssertTrue(create.isEnabled)
        create.tap()

        // MARK: Lands in its Bot Chat
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 40), "the Bot Chat did not open after create")
        shot("bot-chat")
        goBack()

        // MARK: Bots long-press → Agent Settings
        openTab("bots")
        let row = app.element("bot.row.scout")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the new agent is missing from Bots")
        row.press(forDuration: 1.2)
        let settings = app.buttons["Agent Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "context menu has no Agent Settings")
        XCTAssertTrue(app.buttons["Pin"].exists)
        XCTAssertTrue(app.buttons["Hide from Bots"].exists)
        shot("bots-context-menu")
        settings.tap()
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10))
        shot("agent-page")

        // MARK: Model
        tapElement("agent.model")
        XCTAssertTrue(app.element("model.picker").waitForExistence(timeout: 10))
        let modelRow = app.elements(withIdentifierPrefix: "model.row.").element(boundBy: 0)
        XCTAssertTrue(modelRow.waitForExistence(timeout: 10), "no model rows in the picker")
        shot("model-picker")
        modelRow.tap()
        let confirm = app.element("agent.model.confirm")
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        if app.element("model.picker").exists, app.buttons["model.done"].exists { app.buttons["model.done"].tap() }
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10))

        // MARK: Reasoning
        let reasoning = app.element("agent.reasoning")
        if reasoning.exists {
            reasoning.tap()
            let high = app.buttons["High"]
            if high.waitForExistence(timeout: 3) { high.tap() }
            shot("reasoning")
        }

        // MARK: Skill and toolset
        tapElement("agent.skills")
        let skill = app.elements(withIdentifierPrefix: "skill.").element(boundBy: 0)
        XCTAssertTrue(skill.waitForExistence(timeout: 15), "no skills listed")
        let skillBefore = skill.value as? String
        flip(skill)
        shot("skills")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { (skill.value as? String) != skillBefore }, "the skill switch did not flip"
        )
        goBack()
        tapElement("agent.tools")
        let toolset = app.elements(withIdentifierPrefix: "toolset.").element(boundBy: 0)
        XCTAssertTrue(toolset.waitForExistence(timeout: 15), "no toolsets listed")
        let toolBefore = toolset.value as? String
        flip(toolset)
        shot("tools")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { (toolset.value as? String) != toolBefore }, "the toolset switch did not flip"
        )
        goBack()

        // MARK: Instructions
        tapElement("agent.instructions")
        let editor = app.element("instructions.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText(" Always cite sources.")
        shot("instructions")
        tapElement("instructions.save")
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10), "saving the instructions did not close the editor")

        // MARK: Look: colour, pinned, hidden
        tapElement("agent.color.E5484D")
        let pinned = app.element("agent.pinned")
        reveal(pinned)
        flip(pinned)
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { (pinned.value as? String) == "1" }, "Pinned did not switch on")
        let hidden = app.element("agent.hidden")
        reveal(hidden)
        flip(hidden)
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { (hidden.value as? String) == "1" }, "Hidden did not switch on")
        shot("look")
        flip(hidden)
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { (hidden.value as? String) == "0" }, "Hidden did not switch off")

        // MARK: Photo (system picker; best effort, the picker is out of process)
        let photo = app.element("agent.photo")
        reveal(photo)
        photo.tap()
        sleep(2)
        shot("photo-picker")
        // The system picker runs out of process; picking from it is not automated, closing it must leave the page usable.
        for label in ["Close", "Cancel"] where app.buttons[label].exists {
            app.buttons[label].tap()
            break
        }
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10), "the agent page did not come back")
        shot("after-photo")

        // MARK: Rename
        let name = app.element("agent.title")
        for _ in 0..<8 where !name.isHittable { app.swipeDown() }
        replaceText(in: name, with: "Scout Prime")
        app.element("agent.description").tap()
        sleep(2)
        shot("renamed")
        XCTAssertTrue(app.navigationBars["Scout Prime"].waitForExistence(timeout: 10), "the rename did not reach the title")

        // MARK: Duplicate
        tapElement("agent.duplicate")
        XCTAssertTrue(app.element("newAgent.sheet").waitForExistence(timeout: 10))
        XCTAssertEqual(app.element("newAgent.handle").value as? String, "scout-2", "duplicate picks the next free handle")
        shot("duplicate-sheet")
        app.buttons["newAgent.create"].tap()
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 40), "the duplicate's Bot Chat did not open")
        goBack()

        // MARK: New Chat with… → merged list with a badge
        openTab("chats")
        let compose = app.element("chats.new")
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        compose.press(forDuration: 1.2)
        let withScout = app.buttons["chats.newWith.scout"]
        XCTAssertTrue(withScout.waitForExistence(timeout: 5), "long-press on compose lists no agents")
        shot("new-chat-with")
        withScout.tap()
        let composer = app.element("composer.text")
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        composer.tap()
        composer.typeText("Hello from the scout chat")
        app.buttons["composer.send"].tap()
        sleep(4)
        shot("scout-chat")
        goBack()
        let badge = app.element("chat.row.agent")
        XCTAssertTrue(badge.waitForExistence(timeout: 30), "a chat of a non-default agent shows no avatar badge")
        shot("chats-badge")

        // Search finds it by its agent's chat.
        let search = app.searchFields.firstMatch
        if search.waitForExistence(timeout: 5) {
            search.tap()
            search.typeText("scout chat")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'scout chat'")).firstMatch
                .waitForExistence(timeout: 15), "search did not find the agent's chat")
            shot("search")
        }

        // MARK: Delete both
        deleteAgents(["scout-2", "scout"], required: true)
        shot("deleted")
    }
}
