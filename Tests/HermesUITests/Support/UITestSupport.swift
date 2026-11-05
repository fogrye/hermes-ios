import XCTest

/// Shared launch/sign-in helpers for UI tests that run against the live test dashboard.
///
/// The dashboard allows 10 password sign-ins per minute for everyone, so tests reuse the Keychain session:
/// `launchSignedIn()` signs in only when the login screen shows.
@MainActor
enum UITestSupport {
    static let server = "http://127.0.0.1:9119"
    static let username = "tester"
    static let password = "g6R6KpqgRXB2paKl"

    /// Launches the app pointed at the test dashboard. `resetState` forgets the stored account first.
    static func launch(resetState: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        if resetState { app.launchArguments += ["-HermesResetState", "YES"] }
        app.launchEnvironment["HERMES_UITEST_SERVER"] = server
        app.launch()
        return app
    }

    /// Launches without resetting; signs in through the login screen when there is no stored session.
    static func launchSignedIn(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = launch(resetState: false)
        let login = app.textFields["login.url"]
        let tabs = app.tabBars.firstMatch
        let deadline = Date().addingTimeInterval(20)
        while !login.exists && !tabs.exists && Date() < deadline {
            _ = tabs.waitForExistence(timeout: 0.25)
        }
        if login.exists { signIn(app, file: file, line: line) }
        XCTAssertTrue(tabs.waitForExistence(timeout: 30), "main UI did not appear", file: file, line: line)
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
        // iOS offers to save the password shortly after the main UI appears; dismiss it so it cannot cover the app.
        // Once the tab bar is up, allow a short grace period for the prompt, then move on.
        let notNow = app.buttons["Not Now"]
        let tabs = app.tabBars.firstMatch
        let deadline = Date().addingTimeInterval(16)
        var tabsSeenAt: Date?
        while Date() < deadline {
            if notNow.exists {
                notNow.tap()
                // Taps during the sheet's dismiss animation are swallowed: wait it out.
                _ = notNow.waitForNonExistence(timeout: 5)
                Thread.sleep(forTimeInterval: 1)
                break
            }
            if tabs.exists {
                tabsSeenAt = tabsSeenAt ?? Date()
                if Date().timeIntervalSince(tabsSeenAt!) > 9 { break }
            }
            _ = notNow.waitForExistence(timeout: 0.25)
        }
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
}
