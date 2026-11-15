import XCTest

/// Hardware keyboard: the ⌘ shortcuts of the shell and the chat. XCUITest's `typeKey` does not deliver plain Return, Escape
/// or the arrows to the composer reliably on the simulator, so those keys are covered by `ComposerKeyRouterTests` and were
/// checked by hand with real HID events, not here.
@MainActor
class KeyboardUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }
    override nonisolated class var screenPrefix: String { "keyboard-ui" }

    private var composer: XCUIElement { app.element("composer.text") }

    private func openNewChatWithCommandN() {
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "⌘N opens a new chat")
    }

    func testCommandWClosesTheChatAndCommandNOpensAnother() throws {
        try launchOnTestServer()
        openNewChatWithCommandN()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.element("chats.new").waitForExistence(timeout: 10), "⌘W goes back to the chat list")
        XCTAssertFalse(composer.exists)
    }

    func testTabShortcutsAndSettings() throws {
        try launchOnTestServer()
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.element("tab.bots").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("tab.bots").isSelected, "⌘2 selects Bots")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.element("tab.scheduled").isSelected, "⌘3 selects Schedules")
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(app.element("tab.settings").isSelected, "⌘4 selects Settings")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.element("tab.chats").isSelected, "⌘1 selects Chats")
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.element("tab.settings").isSelected, "⌘, opens Settings")
    }

    func testShortcutListAndSearch() throws {
        try launchOnTestServer()
        app.typeKey("/", modifierFlags: .command)
        XCTAssertTrue(app.element("shortcuts.list").waitForExistence(timeout: 10), "⌘/ lists the shortcuts")
        shot("shortcut-list")
        app.buttons["Done"].tap()

        app.typeKey("k", modifierFlags: .command)
        let search = app.textFields["Search sessions"]
        XCTAssertTrue(search.waitForExistence(timeout: 10), "⌘K opens the search field")
    }
}
