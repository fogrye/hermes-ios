import XCTest

/// Shared launch/sign-in helpers for UI tests that run against a live dashboard.
///
/// The dashboard and test account come from the test runner's environment (`scripts/test.sh ui` sets them; with
/// xcodebuild pass `TEST_RUNNER_HERMES_UITEST_SERVER` / `_USERNAME` / `_PASSWORD`). Without them the tests skip.
///
/// The dashboard allows 10 password sign-ins per minute for everyone, so tests reuse the Keychain session:
/// `launchSignedIn()` signs in only when the login screen shows, and signs out of a session that no longer works
/// (for example one stored for a dashboard that has since gone away).
@MainActor
enum UITestSupport {
    nonisolated private static let environment = ProcessInfo.processInfo.environment
    nonisolated static let server = environment["HERMES_UITEST_SERVER"] ?? ""
    nonisolated static let username = environment["HERMES_UITEST_USERNAME"] ?? ""
    nonisolated static let password = environment["HERMES_UITEST_PASSWORD"] ?? ""

    /// Skips the calling test when no live dashboard is configured. Callable from XCTest's nonisolated `setUp`.
    nonisolated static func requireLiveDashboard() throws {
        guard !server.isEmpty, !username.isEmpty, !password.isEmpty else {
            throw XCTSkip("Set HERMES_UITEST_SERVER, HERMES_UITEST_USERNAME and HERMES_UITEST_PASSWORD to run live UI tests.")
        }
    }

    /// Polls `condition` on the run loop (no sleeping) until it holds or `timeout` passes.
    @discardableResult
    static func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    /// Launches the app pointed at the test dashboard. `resetState` forgets the stored account first.
    static func launch(resetState: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        if resetState { app.launchArguments += ["-HermesResetState", "YES"] }
        app.launchEnvironment["HERMES_UITEST_SERVER"] = server
        app.launch()
        return app
    }

    /// For tests that create, edit or delete data. A stored session of another dashboard (the user's real one) would be
    /// reused by `launchSignedIn`, so this always starts clean, signs in to the test server and refuses to go on unless
    /// Settings shows that server as the gateway.
    static func launchOnTestServer(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = launch(resetState: true)
        XCTAssertTrue(app.textFields["login.url"].waitForExistence(timeout: 20), "login screen missing", file: file, line: line)
        signIn(app, file: file, line: line)
        XCTAssertTrue(app.tab("chats").waitForExistence(timeout: 30), "main UI did not appear", file: file, line: line)
        app.selectTab("settings", file: file, line: line)
        let gateway = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", server)).firstMatch
        if !gateway.waitForExistence(timeout: 10) {
            XCTFail("the app is not signed in to \(server): refusing to mutate", file: file, line: line)
            fatalError("wrong dashboard")
        }
        app.selectTab("chats", file: file, line: line)
        return app
    }

    /// Launches without resetting; signs in through the login screen when there is no stored session.
    static func launchSignedIn(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        var app = launch(resetState: false)
        let login = app.textFields["login.url"]
        let tabs = app.tab("chats")
        waitUntil(timeout: 20) { login.exists || tabs.exists }
        if tabs.exists {
            // A stored session can be dead (its dashboard gone, credentials revoked): the chat list then never loads.
            // Start clean instead of failing for a reason that has nothing to do with the test.
            if !app.element("chats.list").waitForExistence(timeout: 15) {
                app.terminate()
                app = launch(resetState: true)
            }
        }
        if app.textFields["login.url"].waitForExistence(timeout: 20) { signIn(app, file: file, line: line) }
        XCTAssertTrue(app.tab("chats").waitForExistence(timeout: 30), "main UI did not appear", file: file, line: line)
        return app
    }

    /// Drives the login screen with the test credentials (the URL is pre-filled from the launch environment).
    static func signIn(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let user = app.textFields["login.username"]
        if !user.exists {
            // Detection normally starts by itself for the pre-filled URL; tap Continue if it did not.
            let next = app.buttons["login.continue"]
            if next.waitForExistence(timeout: 2) { next.tap() }
        }
        XCTAssertTrue(user.waitForExistence(timeout: 20), "password form did not appear", file: file, line: line)
        user.tap()
        user.typeText(username)
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText(Self.password)
        app.buttons["login.signIn"].tap()
        dismissSavePasswordPrompt(in: app)
    }

    /// iOS offers to save the password shortly after the main UI appears; dismiss it so it cannot cover the app.
    /// Waits for whichever comes first: the prompt, or the main UI plus a short grace period for the prompt.
    private static func dismissSavePasswordPrompt(in app: XCUIApplication) {
        let notNow = app.buttons["Not Now"]
        let tabs = app.tab("chats")
        var tabsSeenAt: Date?
        waitUntil(timeout: 16) {
            if notNow.exists { return true }
            if tabs.exists {
                tabsSeenAt = tabsSeenAt ?? Date()
                return Date().timeIntervalSince(tabsSeenAt ?? Date()) > 9
            }
            return false
        }
        guard notNow.exists else { return }
        notNow.tap()
        // Taps during the sheet's dismiss animation are swallowed: wait until it is gone and the tabs take taps again.
        _ = notNow.waitForNonExistence(timeout: 5)
        waitUntil(timeout: 5) { tabs.isHittable }
    }
}

extension XCUIApplication {
    /// Any element (whatever its type) with this accessibility identifier.
    func element(_ identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Elements whose identifier starts with `prefix`.
    func elements(withIdentifierPrefix prefix: String) -> XCUIElementQuery {
        descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    /// A main tab (`chats`, `bots`, `settings`) by its accessibility identifier: works for the iPhone tab bar at the
    /// bottom and for the floating tab bar at the top on iPad, which `tabBars.buttons[...]` does not reliably match.
    func tab(_ name: String) -> XCUIElement {
        element("tab.\(name)")
    }

    /// Taps a tab until it is selected. A system sheet that is still animating away (the Save Password prompt)
    /// swallows the first tap, so one tap is not reliable right after signing in. Found by identifier, so it
    /// works for the bottom tab bar on iPhone and the top tab bar on iPad.
    func selectTab(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let tab = tab(name)
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(name) missing", file: file, line: line)
        for _ in 0..<5 {
            tab.tap()
            if UITestSupport.waitUntil(timeout: 2, { tab.isSelected }) { return }
        }
        XCTFail("tab \(name) could not be selected", file: file, line: line)
    }
}
