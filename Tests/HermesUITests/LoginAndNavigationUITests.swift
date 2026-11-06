import XCTest

/// Login, tab navigation, opening a chat and signing out against the read-only test dashboard.
///
/// Seed data it expects: at least one stored session, one of them pinned on the server (the README's "List two fruits").
@MainActor
final class LoginAndNavigationUITests: LiveUITestCase {
    func testSearchFiltersTheChatList() throws {
        try launchOnTestServer()
        XCTAssertTrue(
            app.element("chats.list").waitForExistence(timeout: 20),
            "chat list missing (login screen, error state or slow load?)"
        )

        let searchField = app.searchFields["Search sessions"]
        let plainField = app.textFields["Search sessions"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5) || plainField.waitForExistence(timeout: 2), "search field missing")
        let search = searchField.exists ? searchField : plainField
        // On the iOS 26.5 simulator the first tap can be swallowed while the tab bar settles: tap until the keyboard is up.
        for _ in 0..<4 where !app.keyboards.firstMatch.exists {
            search.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 2)
        }
        search.typeText("zzzz-no-such-session-zzzz")

        XCTAssertTrue(
            app.element("chats.emptySearch").waitForExistence(timeout: 10),
            "a query nothing matches must show the empty search state"
        )
        XCTAssertEqual(app.elements(withIdentifierPrefix: "chat.row.").count, 0)
    }

    /// The Chats tab keeps its search field (under a large title) on first show and when re-selected; Bots has none.
    func testSearchFieldsSurviveTabSwitches() throws {
        try launchOnTestServer()
        XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 20), "chat list missing")
        func hasField(_ name: String) -> Bool {
            app.searchFields[name].waitForExistence(timeout: 5) || app.textFields[name].waitForExistence(timeout: 2)
        }
        XCTAssertTrue(hasField("Search sessions"), "Chats search field missing on first show")
        for _ in 0..<2 {
            app.selectTab("bots")
            XCTAssertTrue(app.element("bots.list").waitForExistence(timeout: 15), "bots list did not load")
            XCTAssertFalse(hasField("Search profiles..."), "Bots has no search field")
            XCTAssertFalse(app.navigationBars["Bots"].staticTexts["Bots"].exists && app.navigationBars["Bots"].frame.height < 60,
                           "Bots must keep a large title")
            app.selectTab("chats")
            XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 10))
            XCTAssertTrue(hasField("Search sessions"), "Chats search field missing after re-selecting the tab")
        }
    }

    func testSignInBrowseTabsOpenAChatAndSignOut() {
        app = UITestSupport.launchAtLogin(server: server)

        // Login: URL pre-filled from HERMES_UITEST_SERVER, password method discovered.
        let url = app.textFields["login.url"]
        XCTAssertTrue(url.waitForExistence(timeout: 10))
        XCTAssertEqual(url.value as? String, server)
        UITestSupport.signIn(app)

        // Chats: sessions incl. a Pinned section.
        XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 30), "chat list did not appear after sign-in")
        // The live test dashboard keeps one pinned session ("List two fruits").
        XCTAssertTrue(app.element("chats.section.pinned").waitForExistence(timeout: 15), "Pinned section missing")
        let rows = app.elements(withIdentifierPrefix: "chat.row.")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(rows.count, 1)
        XCTAssertTrue(app.element("chats.new").exists)

        // Bots tab.
        app.selectTab("bots")
        XCTAssertTrue(app.element("bots.list").waitForExistence(timeout: 15), "bots list did not load")

        // Settings tab.
        app.selectTab("settings")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Account"].waitForExistence(timeout: 5))
        let gateway = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", server)).firstMatch
        XCTAssertTrue(gateway.waitForExistence(timeout: 5), "gateway URL should be listed")

        // Back to Chats, open the first chat.
        app.selectTab("chats")
        let firstRow = app.elements(withIdentifierPrefix: "chat.row.").firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10))
        firstRow.tap()
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 20), "chat screen did not open")
        goBack()
        XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 10))

        // Sign out (with confirmation) returns to the login screen.
        app.selectTab("settings")
        let signOut = app.buttons["settings.signOut"]
        // The button is the last row of a lazily rendered form: scroll until it exists.
        for _ in 0..<5 where !signOut.exists { app.swipeUp() }
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        signOut.tap()
        // The confirmation dialog exposes the destructive button under the identifier (twice on iOS 26).
        let confirm = app.buttons.matching(identifier: "settings.signOut.confirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "sign-out confirmation did not appear")
        confirm.tap()
        XCTAssertTrue(app.textFields["login.url"].waitForExistence(timeout: 10), "sign-out should return to Login")
    }
}
