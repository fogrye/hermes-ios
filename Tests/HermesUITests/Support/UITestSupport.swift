import XCTest

/// Launch/sign-in helpers for UI tests that run against a live dashboard.
///
/// Configuration comes from the test runner's environment (`scripts/test.sh ui` sets it; with xcodebuild pass the
/// `TEST_RUNNER_` prefixed names). Without it the tests skip.
///
/// - `HERMES_UITEST_SERVER`, `_USERNAME`, `_PASSWORD`: the dashboard for read-only classes.
/// - `HERMES_UITEST_MUTATE_URL` (same account): the throwaway dashboard for classes that create, edit or delete data
///   or run model turns. Without it those classes skip, so nothing ever mutates the read-only dashboard.
///
/// Every test launches through `launchOnTestServer`: it resets all app state (account and preferences), signs in to
/// the dashboard under test and refuses to go on unless Settings shows that dashboard as the gateway.
@MainActor
enum UITestSupport {
    nonisolated private static let environment = ProcessInfo.processInfo.environment
    nonisolated static let readServer = environment["HERMES_UITEST_SERVER"] ?? ""
    nonisolated static let mutateServer = environment["HERMES_UITEST_MUTATE_URL"] ?? ""
    nonisolated static let username = environment["HERMES_UITEST_USERNAME"] ?? ""
    /// A fake APNs token the Debug app registers with the server's notification plugin (a simulator never gets a real one);
    /// with it the notification tests run, without it they skip.
    nonisolated static let pushToken = environment["HERMES_UITEST_PUSH_TOKEN"] ?? ""
    nonisolated static let password = environment["HERMES_UITEST_PASSWORD"] ?? ""
    /// The notification QA relay (`POST <url>` with `Bearer <secret>` hands a push to `simctl push`), for tests that send a push by hand.
    nonisolated static let relayURL = environment["HERMES_UITEST_RELAY_URL"] ?? ""
    nonisolated static let relaySecret = environment["HERMES_UITEST_RELAY_SECRET"] ?? ""
    nonisolated static let manualApprovals = environment["HERMES_UITEST_MANUAL_APPROVALS"] == "1"
    /// Set when the machine running the tests fires the event a test waits for (a cron run, a message to a group chat).
    nonisolated static let hostFiresEvents = environment["HERMES_UITEST_HOST_EVENTS"] == "1"
    nonisolated static let screens = environment["HERMES_UITEST_SCREENS"] ?? "/tmp/hermes-ios/screens"

    /// The dashboard a class works against; skips the calling test when it is not configured.
    nonisolated static func requireServer(mutating: Bool) throws -> String {
        let server = mutating ? mutateServer : readServer
        guard !server.isEmpty, !username.isEmpty, !password.isEmpty else {
            throw XCTSkip(
                mutating
                    ? "Set HERMES_UITEST_MUTATE_URL (a throwaway dashboard), HERMES_UITEST_USERNAME and HERMES_UITEST_PASSWORD."
                    : "Set HERMES_UITEST_SERVER, HERMES_UITEST_USERNAME and HERMES_UITEST_PASSWORD to run live UI tests."
            )
        }
        return server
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

    /// Launches the app on a clean slate (no account, default preferences) with the login URL pre-filled.
    static func launchAtLogin(server: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-HermesResetState", "YES"]
        app.launchEnvironment["HERMES_UITEST_SERVER"] = server
        if !pushToken.isEmpty { app.launchEnvironment["HERMES_UITEST_PUSH_TOKEN"] = pushToken }
        app.launch()
        return app
    }

    /// The only way tests get a signed-in app. Fails (and skips the rest of the test) unless Settings lists `server` as
    /// the gateway, so a stray session can never be mutated.
    static func launchOnTestServer(server: String, file: StaticString = #filePath, line: UInt = #line) throws -> XCUIApplication {
        let app = launchAtLogin(server: server)
        XCTAssertTrue(app.textFields["login.url"].waitForExistence(timeout: 20), "login screen missing", file: file, line: line)
        signIn(app, file: file, line: line)
        XCTAssertTrue(app.tab("chats").waitForExistence(timeout: 30), "main UI did not appear", file: file, line: line)
        app.selectTab("settings", file: file, line: line)
        // Settings shows the gateway's host (no scheme, no port).
        let host = URL(string: server)?.host() ?? server
        let gateway = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", host)).firstMatch
        guard gateway.waitForExistence(timeout: 10) else {
            XCTFail("the app is not signed in to \(server): refusing to continue", file: file, line: line)
            throw XCTSkip("wrong dashboard")
        }
        app.selectTab("chats", file: file, line: line)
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

extension XCUIElement {
    /// `waitForExistence` without its first pause: XCTest looks for the first time a second after the call, also for an
    /// element that is already there.
    @discardableResult
    func appears(_ timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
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

    /// The Chats search field: opened with the magnifier in the bar (the custom glass field replaces the bar).
    func revealChatSearch(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "chat list missing", file: file, line: line)
        let field = textFields["Search sessions"]
        if !field.isHittable {
            let magnifier = buttons["chats.search"]
            XCTAssertTrue(magnifier.waitForExistence(timeout: 5), "the search magnifier is missing", file: file, line: line)
            magnifier.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the search field did not open", file: file, line: line)
        return field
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
