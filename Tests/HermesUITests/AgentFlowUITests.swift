import XCTest

/// The whole agent lifecycle against the throwaway mutation dashboard (it creates, edits and deletes agents): New Agent
/// sheet → Bot Chat → Bots long-press → agent page (model, reasoning, skill, tool, instructions, look, rename) →
/// Duplicate → New Chat with… → badge in the merged list → delete.
///
/// Only runs with `HERMES_UITEST_MUTATE_URL` set. Screenshots of each step go to `HERMES_UITEST_SCREENS`
/// (default `/tmp/hermes-ios/screens`) as `agents-ui-NN-<step>.png`.
@MainActor
class AgentFlowUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }
    override nonisolated class var screenPrefix: String { "agents-ui" }

    private static let handles = ["scout-2", "scout"]

    /// Scrolls the frontmost list (down first, then back up) until `element` is on screen.
    private func reveal(_ element: XCUIElement, maxSwipes: Int = 8) {
        for up in [true, false] {
            var swipes = 0
            while !(element.exists && element.isHittable), swipes < maxSwipes {
                if up { app.swipeUp() } else { app.swipeDown() }
                swipes += 1
            }
            if element.exists && element.isHittable { return }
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
        // A tap in the middle of a right-aligned value can leave the caret before the text: tap at the field's far right
        // edge so it lands after it (only when the field is clear of the keyboard, whose bottom row has a dictation key).
        let keyboard = app.keyboards.firstMatch
        if field.isHittable, !keyboard.exists || field.frame.maxY < keyboard.frame.minY {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        }
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: max(current.count, 24) + 2))
        field.typeText(text)
    }

    /// Selects a tab. A scrolled list minimizes the tab bar (no tab button to tap): when that tab's root screen is already
    /// showing there is nothing to do, otherwise scroll back up first.
    private func openTab(_ name: String) {
        if app.navigationBars[name.capitalized].exists { return }
        _ = app.tab(name).waitForExistence(timeout: 15)
        for _ in 0..<4 where !app.tab(name).exists { app.swipeDown() }
        app.selectTab(name)
    }

    /// Deletes agents from Settings → Agents → their page. A handle that is not listed is skipped unless `required`.
    private func deleteAgents(_ handles: [String], required: Bool) {
        for handle in handles {
            openTab("settings")
            if app.element("settings.agents").waitForExistence(timeout: 10) { app.element("settings.agents").tap() }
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

    func testAgentLifecycle() throws {
        try launchOnTestServer()
        // Leftovers of an earlier run go first; a failing run removes what it created.
        deleteAgents(Self.handles, required: false)
        addTeardownBlock { @MainActor in
            if (self.testRun?.totalFailureCount ?? 0) > 0 { self.deleteAgents(Self.handles, required: false) }
        }

        createScout()
        openAgentSettingsFromBots()
        chooseModelAndReasoning()
        toggleSkillAndToolset()
        editInstructions()
        changeLook()
        openPhotoPicker()
        renameAgent()
        duplicateAgent()
        startChatWithScout()
        deleteAgents(Self.handles, required: true)
        shot("deleted")
    }

    // MARK: Steps

    /// Create "scout" from Settings; it lands in its Bot Chat.
    private func createScout() {
        openTab("settings")
        if app.element("settings.agents").waitForExistence(timeout: 10) { app.element("settings.agents").tap() }
        tapElement("agents.new")
        XCTAssertTrue(app.element("newAgent.sheet").waitForExistence(timeout: 10))
        shot("new-agent-empty")
        let title = app.element("newAgent.title")
        title.tap()
        title.typeText("Scout")
        XCTAssertEqual(app.element("newAgent.handle").value as? String, "scout", "the handle follows the title")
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
        let handle = app.element("newAgent.handle")
        reveal(handle)
        replaceText(in: handle, with: "root")
        XCTAssertTrue(app.element("newAgent.handleProblem").waitForExistence(timeout: 3), "reserved handle message missing")
        XCTAssertFalse(app.buttons["newAgent.create"].isEnabled)
        shot("new-agent-reserved")
        replaceText(in: handle, with: "scout")
        let create = app.buttons["newAgent.create"]
        XCTAssertTrue(create.isEnabled)
        create.tap()

        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 40), "the Bot Chat did not open after create")
        shot("bot-chat")
        goBack()
    }

    /// Bots long-press → Agent Settings.
    private func openAgentSettingsFromBots() {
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
    }

    private func chooseModelAndReasoning() {
        let modelRowOnPage = app.element("agent.model")
        tapElement("agent.model")
        XCTAssertTrue(app.element("model.picker").waitForExistence(timeout: 10))
        let modelRow = app.elements(withIdentifierPrefix: "model.row.").element(boundBy: 0)
        XCTAssertTrue(modelRow.waitForExistence(timeout: 10), "no model rows in the picker")
        shot("model-picker")
        modelRow.tap()
        // Switching a model that changes the agent's settings asks first.
        let confirm = app.element("agent.model.confirm")
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        let done = app.buttons["model.done"]
        if done.exists { done.tap() }
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10))
        XCTAssertTrue(modelRowOnPage.waitForExistence(timeout: 10), "the Model row is back")

        // The picked model decides whether the page offers a reasoning level.
        let reasoning = app.element("agent.reasoning")
        XCTAssertTrue(reasoning.waitForExistence(timeout: 10), "the picked model offers a reasoning level")
        reasoning.tap()
        let high = app.buttons["High"]
        XCTAssertTrue(high.waitForExistence(timeout: 5), "the reasoning menu lists High")
        high.tap()
        // The picker row reads as label and value ("Reasoning", "High").
        func shown() -> String { "\(app.element("agent.reasoning").label) \((app.element("agent.reasoning").value as? String) ?? "")" }
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { shown().contains("High") }, "Reasoning did not switch to High: \(shown())")
        shot("reasoning")
    }

    private func toggleSkillAndToolset() {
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
    }

    private func editInstructions() {
        tapElement("agent.instructions")
        let editor = app.element("instructions.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText(" Always cite sources.")
        shot("instructions")
        tapElement("instructions.save")
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10), "saving the instructions did not close the editor")
    }

    /// Colour, pinned, hidden.
    private func changeLook() {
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
    }

    /// The system picker runs out of process; picking from it is not automated, closing it must leave the page usable.
    private func openPhotoPicker() {
        let photo = app.element("agent.photo")
        reveal(photo)
        photo.tap()
        let close = app.buttons["Close"]
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { close.exists || cancel.exists }, "the photo picker did not open")
        shot("photo-picker")
        (close.exists ? close : cancel).tap()
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10), "the agent page did not come back")
        shot("after-photo")
    }

    private func renameAgent() {
        let name = app.element("agent.title")
        for _ in 0..<8 where !name.isHittable { app.swipeDown() }
        replaceText(in: name, with: "Scout Prime")
        app.element("agent.description").tap()
        XCTAssertTrue(app.navigationBars["Scout Prime"].waitForExistence(timeout: 10), "the rename did not reach the title")
        shot("renamed")
    }

    /// Duplicate picks the next free handle and lands in the copy's Bot Chat.
    private func duplicateAgent() {
        tapElement("agent.duplicate")
        XCTAssertTrue(app.element("newAgent.sheet").waitForExistence(timeout: 10))
        XCTAssertEqual(app.element("newAgent.handle").value as? String, "scout-2", "duplicate picks the next free handle")
        shot("duplicate-sheet")
        app.buttons["newAgent.create"].tap()
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 40), "the duplicate's Bot Chat did not open")
        goBack()
    }

    /// New Chat with… → merged list with a badge; search finds the chat.
    private func startChatWithScout() {
        openTab("chats")
        let compose = app.element("chats.new")
        XCTAssertTrue(compose.waitForExistence(timeout: 15))
        compose.press(forDuration: 1.2)
        // The menu items carry the identifier on iOS 26; on iOS 27 only their title (the agent's name) is exposed.
        let withScout = app.buttons.matching(
            NSPredicate(format: "identifier == 'chats.newWith.scout' OR label == 'Scout Prime'")
        ).firstMatch
        XCTAssertTrue(withScout.waitForExistence(timeout: 5), "long-press on compose lists no agents")
        shot("new-chat-with")
        withScout.tap()
        let composer = app.element("composer.text")
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        composer.tap()
        composer.typeText("Hello from the scout chat")
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.element("chat.message.user").waitForExistence(timeout: 20), "the sent message did not appear")
        shot("scout-chat")
        goBack()
        XCTAssertTrue(
            app.element("chat.row.agent").waitForExistence(timeout: 30), "a chat of a non-default agent shows no avatar badge"
        )
        shot("chats-badge")

        let search = app.revealChatSearch()
        search.tap()
        search.typeText("scout chat")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'scout chat'")).firstMatch.waitForExistence(timeout: 15),
            "search did not find the agent's chat"
        )
        shot("search")
        // The keyboard covers the tab bar (its dictation key sits where the Settings tab is): put it away.
        search.typeText(XCUIKeyboardKey.return.rawValue)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the Search key dismisses the keyboard")
    }
}
