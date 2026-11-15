import XCTest

/// An agent's memory against the throwaway mutation dashboard: Settings → Hermes → Memory → both files with their
/// budgets → search → edit an entry and put it back → the use-in-chats switches → providers (a form, and the way back
/// to built-in only) → delete → Clear asks first.
///
/// Only runs with `HERMES_UITEST_MUTATE_URL` set. The dashboard's default agent needs a `MEMORY.md` with the entries
/// "Prefers metric units." and, to exercise Delete, "Delete me (UI test)" (the step is skipped when it is not there),
/// and a `USER.md` with at least one entry. Screenshots go to `HERMES_UITEST_SCREENS` as `memory-ui-NN-<step>.png`.
@MainActor
class MemoryFlowUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }
    override nonisolated class var screenPrefix: String { "memory-ui" }

    private func memoryBudget() -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Agent Notes budget")).firstMatch
    }

    private func entry(containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func tapElement(_ id: String, wait: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.element(id)
        for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: wait), "\(id) missing", file: file, line: line)
        element.tap()
    }

    /// Replaces the editor's text.
    private func type(_ text: String) {
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "the editor is missing")
        editor.tap()
        let current = (editor.value as? String) ?? ""
        editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        editor.typeText(text)
    }

    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    func testMemoryLifecycle() throws {
        try launchOnTestServer()
        openMemory()
        showsBothFilesWithTheirBudgets()
        search()
        editAndRestore()
        switches()
        providers()
        deleteSentinel()
        clearAsksFirst()
    }

    // MARK: Steps

    private func openMemory() {
        app.selectTab("settings")
        if app.element("settings.agents").waitForExistence(timeout: 10) { app.element("settings.agents").tap() }
        let row = app.element("agent.row.default")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "Hermes is missing from Settings")
        row.tap()
        XCTAssertTrue(app.element("agent.page").waitForExistence(timeout: 10))
        tapElement("agent.memory")
        XCTAssertTrue(app.element("memory.view").waitForExistence(timeout: 10), "the Memory screen did not open")
        XCTAssertTrue(entry(containing: "Prefers metric units.").waitForExistence(timeout: 15), "the seed entries did not load")
        shot("memory")
    }

    private func showsBothFilesWithTheirBudgets() {
        XCTAssertTrue(app.element("memory.section.memory").exists)
        XCTAssertTrue(app.element("memory.section.user").exists)
        let budget = memoryBudget()
        XCTAssertTrue(budget.exists, "the MEMORY.md budget is missing")
        XCTAssertTrue((budget.value as? String)?.hasSuffix("characters used") == true, "budget: \(budget.value ?? "nil")")
    }

    private func search() {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the search field is missing")
        field.tap()
        field.typeText("metric")
        XCTAssertTrue(entry(containing: "Prefers metric units.").waitForExistence(timeout: 5))
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 5) { !self.memoryBudget().exists },
            "a search shows only the matching entries"
        )
        shot("search")
        field.typeText("zzzz")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 5) { !self.entry(containing: "Prefers metric units.").exists },
            "no entry should match the second word"
        )
        shot("search-empty")
        if field.buttons["Clear text"].exists { field.buttons["Clear text"].tap() }
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
        XCTAssertTrue(memoryBudget().waitForExistence(timeout: 5), "the lists did not come back")
    }

    private func editAndRestore() {
        let original = "Prefers metric units."
        let edited = "Prefers metric units and Celsius."
        entry(containing: original).tap()
        XCTAssertTrue(app.element("memory.editor").waitForExistence(timeout: 10))
        type(edited)
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'characters of MEMORY.md'")).firstMatch.exists,
            "the editor shows the budget"
        )
        shot("editor")
        tapElement("memory.editor.save")
        XCTAssertTrue(app.element("memory.view").waitForExistence(timeout: 10), "saving did not close the editor")
        XCTAssertTrue(entry(containing: edited).waitForExistence(timeout: 15), "the edit did not show in the list")
        shot("edited")

        entry(containing: edited).tap()
        XCTAssertTrue(app.element("memory.editor").waitForExistence(timeout: 10))
        type(original)
        tapElement("memory.editor.save")
        XCTAssertTrue(entry(containing: original).waitForExistence(timeout: 15), "the entry was not put back")
        XCTAssertFalse(entry(containing: edited).exists)
    }

    private func switches() {
        let toggle = app.element("memory.switch.user")
        for _ in 0..<6 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "the USER.md switch is missing")
        let before = toggle.value as? String
        flip(toggle)
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { (toggle.value as? String) != before }, "the switch did not flip")
        shot("switch-off")
        flip(toggle)
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { (toggle.value as? String) == before }, "the switch did not flip back")
    }

    private func providers() {
        tapElement("memory.provider")
        XCTAssertTrue(app.element("memory.providers").waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("memory.provider.builtin").exists)
        let provider = app.elements(withIdentifierPrefix: "memory.provider.")
            .matching(NSPredicate(format: "NOT (identifier IN {'memory.provider.builtin', 'memory.provider.page'})")).firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 15), "the host lists no providers")
        shot("providers")
        provider.tap()
        XCTAssertTrue(app.element("memory.provider.page").waitForExistence(timeout: 10), "the provider page did not open")
        shot("provider-page")
        goBack()
        goBack()
        XCTAssertTrue(app.element("memory.view").waitForExistence(timeout: 10))
    }

    private func deleteSentinel() {
        let sentinel = entry(containing: "Delete me (UI test)")
        for _ in 0..<4 where !sentinel.exists { app.swipeUp() }
        guard sentinel.exists else { return }
        sentinel.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "swipe shows no Delete")
        delete.tap()
        tapElement("memory.delete.confirm")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 15) { !self.entry(containing: "Delete me (UI test)").exists }, "the entry is still listed"
        )
        shot("deleted")
    }

    private func clearAsksFirst() {
        tapElement("memory.clear.user")
        XCTAssertTrue(app.element("memory.clear.confirm").waitForExistence(timeout: 5), "Clear did not ask")
        shot("clear-confirm")
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists { cancel.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap() }
        XCTAssertTrue(app.element("memory.view").waitForExistence(timeout: 5), "the Memory screen is not back")
        XCTAssertFalse(app.buttons["Clear"].exists, "the dialog did not close")
    }
}
