import XCTest

/// Login, tab navigation, opening a chat and signing out against the live test dashboard.
@MainActor
final class LoginAndNavigationUITests: XCTestCase {
    private var app: XCUIApplication?

    override func setUpWithError() throws {
        continueAfterFailure = false
        try UITestSupport.requireLiveDashboard()
    }

    /// On failure, keep what the screen looked like and what the accessibility tree held: "element not found"
    /// alone cannot tell a login screen from an error state from a slow load.
    override func tearDown() async throws {
        if let app, (testRun?.totalFailureCount ?? 0) > 0 {
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "screen-at-failure"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "hierarchy-at-failure"
            tree.lifetime = .keepAlways
            add(tree)
        }
        app = nil
    }

    func testSearchFiltersTheChatList() {
        let app = UITestSupport.launchSignedIn()
        self.app = app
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

    /// The Chats and Bots tabs keep their search field (under a large title) on first show and when re-selected.
    func testSearchFieldsSurviveTabSwitches() {
        let app = UITestSupport.launchSignedIn()
        self.app = app
        XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 20), "chat list missing")
        func hasField(_ name: String) -> Bool {
            app.searchFields[name].waitForExistence(timeout: 5) || app.textFields[name].waitForExistence(timeout: 2)
        }
        XCTAssertTrue(hasField("Search sessions"), "Chats search field missing on first show")
        for _ in 0..<2 {
            selectTab("bots", in: app)
            XCTAssertTrue(app.element("bots.list").waitForExistence(timeout: 15), "bots list did not load")
            XCTAssertTrue(hasField("Search profiles..."), "Bots search field missing")
            XCTAssertFalse(app.navigationBars["Bots"].staticTexts["Bots"].exists && app.navigationBars["Bots"].frame.height < 60,
                           "Bots must keep a large title")
            selectTab("chats", in: app)
            XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 10))
            XCTAssertTrue(hasField("Search sessions"), "Chats search field missing after re-selecting the tab")
        }
    }

    func testSignInBrowseTabsOpenAChatAndSignOut() {
        let app = UITestSupport.launch(resetState: true)
        self.app = app

        // Login: URL pre-filled from HERMES_UITEST_SERVER, password method discovered.
        let url = app.textFields["login.url"]
        XCTAssertTrue(url.waitForExistence(timeout: 10))
        XCTAssertEqual(url.value as? String, UITestSupport.server)
        UITestSupport.signIn(app)

        // Chats: sessions incl. a Pinned section.
        XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 30), "chat list did not appear after sign-in")
        // The live test dashboard keeps one pinned session ("List two fruits").
        XCTAssertTrue(app.element("chats.section.pinned").waitForExistence(timeout: 15), "Pinned section missing")
        let rows = app.elements(withIdentifierPrefix: "chat.row.")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(rows.count, 1)
        XCTAssertTrue(app.buttons["chats.new"].exists)

        // Bots tab.
        selectTab("bots", in: app)
        XCTAssertTrue(app.element("bots.list").waitForExistence(timeout: 15), "bots list did not load")

        // Settings tab.
        selectTab("settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Account"].waitForExistence(timeout: 5))
        let gateway = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", UITestSupport.server)).firstMatch
        XCTAssertTrue(gateway.waitForExistence(timeout: 5), "gateway URL should be listed")

        // Back to Chats, open the first chat.
        selectTab("chats", in: app)
        let firstRow = app.elements(withIdentifierPrefix: "chat.row.").firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10))
        firstRow.tap()
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 20), "chat screen did not open")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.element("chats.list").waitForExistence(timeout: 10))

        // Sign out (with confirmation) returns to the login screen.
        selectTab("settings", in: app)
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

    /// Taps a tab until it is selected. A system sheet that is still animating away (the Save Password prompt)
    /// swallows the first tap, so one tap is not reliable right after signing in. Found by identifier, so it
    /// works for the bottom tab bar on iPhone and the top tab bar on iPad.
    private func selectTab(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let tab = app.tab(name)
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(name) missing", file: file, line: line)
        for _ in 0..<5 {
            tab.tap()
            if UITestSupport.waitUntil(timeout: 2, { tab.isSelected }) { return }
        }
        XCTFail("tab \(name) could not be selected", file: file, line: line)
    }
}
