import XCTest

/// Base of the landscape screenshot audit (`scripts/landscape-audit.sh`). One test method is one screen (or a few of the same
/// area): it navigates by accessibility identifiers, takes the shot in portrait, turns the phone to landscape, takes it
/// again, and turns back. The app signs in at launch with `HERMES_UITEST_TOKEN` (a Debug-only launch hook), so nothing is
/// ever typed to get in.
///
/// Environment (the script forwards it as `TEST_RUNNER_…`): `HERMES_AUDIT_SERVER`, `HERMES_AUDIT_TOKEN`,
/// `HERMES_AUDIT_TAG` (`<device>-<ios>-<appearance>`), `HERMES_AUDIT_SCREENS` (output folder), `HERMES_AUDIT_HOME` (the
/// dashboard's isolated `HERMES_HOME`).
///
/// A screen that cannot be reached fails its own method and nothing else. A finding about the app (a row under the tab
/// bar, say) is written to `audit-<tag>-defects.txt` and does not fail the harness.
@MainActor
class AuditCase: XCTestCase {
    nonisolated private static let environment = ProcessInfo.processInfo.environment
    nonisolated static let server = environment["HERMES_AUDIT_SERVER"] ?? ""
    nonisolated static let token = environment["HERMES_AUDIT_TOKEN"] ?? ""
    nonisolated static let tag = environment["HERMES_AUDIT_TAG"] ?? "dev"
    nonisolated static let screens = environment["HERMES_AUDIT_SCREENS"] ?? "/tmp/hermes-ios/screens"

    var app = XCUIApplication()
    /// Extra launch environment for the next `launch` (a scenario that needs a debug hook, e.g. the scripted voice input).
    var extraLaunchEnvironment: [String: String] = [:]
    /// The orientation the next shot is named after.
    private(set) var isLandscape = false
    /// Names of the shots this method promised (`expect`); tearDown fails the method when one is missing.
    private var promised: [String] = []
    private var taken: Set<String> = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(Self.server.isEmpty, "Run through scripts/landscape-audit.sh (HERMES_AUDIT_SERVER is not set).")
        try? FileManager.default.createDirectory(atPath: Self.screens, withIntermediateDirectories: true)
        XCUIDevice.shared.orientation = .portrait
        // A system alert (notifications, Save Password, local network) must never cover a screen being shot.
        addUIInterruptionMonitor(withDescription: "system alerts") { alert in
            for label in ["Not Now", "Don’t Allow", "Don't Allow", "Cancel", "Allow", "OK"] where alert.buttons[label].firstMatch.exists {
                alert.buttons[label].firstMatch.tap()
                return true
            }
            return false
        }
    }

    override func tearDown() async throws {
        if (testRun?.failureCount ?? 0) > 0 { recordFailureContext() }
        let missing = promised.filter { !taken.contains($0) }
        if testRun?.failureCount == 0, !missing.isEmpty { XCTFail("shots promised but not taken: \(missing)") }
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: Launch

    /// Launches the app on a clean slate. `signedIn` consumes the token at launch; without it the login screen shows.
    /// `reset: false` keeps whatever account and caches the previous launch left (the offline screens).
    @discardableResult
    func launch(signedIn: Bool = true, reset: Bool = true) -> XCUIApplication {
        for attempt in 0..<2 {
            app = XCUIApplication()
            if reset { app.launchArguments += ["-HermesResetState", "YES"] }
            app.launchEnvironment["HERMES_UITEST_SERVER"] = Self.server
            for (key, value) in extraLaunchEnvironment { app.launchEnvironment[key] = value }
            if signedIn, reset { app.launchEnvironment["HERMES_UITEST_TOKEN"] = Self.token }
            app.launch()
            let landmark = signedIn ? app.element("chats.list") : app.textFields["login.url"]
            if landmark.waitForExistence(timeout: 40) { break }
            if attempt == 1 { XCTFail("the app did not reach \(signedIn ? "the main UI" : "the login screen")") }
            app.terminate()
        }
        if signedIn {
            XCTAssertFalse(app.textFields["login.url"].exists, "the token sign-in fell back to the login screen")
            pause(1.0)
        }
        return app
    }

    // MARK: Shots

    /// Promises the shots of this method (`name`, taken in both orientations unless listed with `-portrait` only).
    func expect(_ names: String...) {
        for name in names {
            promised.append("\(name)-portrait")
            promised.append("\(name)-landscape")
        }
    }

    /// Writes the screen as `audit-<tag>-<name>-<portrait|landscape>.png` (the raw buffer; the script turns landscape upright).
    func snap(_ name: String, settle: TimeInterval = 0.5) {
        pause(settle)
        let orientation = isLandscape ? "landscape" : "portrait"
        let path = "\(Self.screens)/audit-\(Self.tag)-\(name)-\(orientation).png"
        let screenshot = XCUIScreen.main.screenshot()
        do {
            try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: path))
        } catch {
            XCTFail("could not write \(path): \(error)")
        }
        taken.insert("\(name)-\(orientation)")
    }

    /// Runs `body` in portrait and then in landscape (left), and leaves the phone upright.
    func inBothOrientations(_ body: () throws -> Void) rethrows {
        rotate(landscape: false)
        try body()
        rotate(landscape: true)
        try body()
        rotate(landscape: false)
    }

    func rotate(landscape: Bool) {
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        isLandscape = landscape
        let window = app.windows.firstMatch
        _ = UITestSupport.waitUntil(timeout: 8) { window.exists && (window.frame.width > window.frame.height) == landscape }
        pause(1.4)
    }

    // MARK: Navigation and input

    func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func element(_ identifier: String) -> XCUIElement { app.element(identifier) }

    /// Taps `target` (waiting for it first); fails the method when it never shows.
    func tap(_ target: XCUIElement, _ what: String, timeout: TimeInterval = 10) {
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "\(what) is missing")
        if !target.isHittable { _ = UITestSupport.waitUntil(timeout: 4) { target.isHittable } }
        target.tap()
        pause(0.6)
    }

    @discardableResult
    func tapIfPresent(_ target: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        guard target.waitForExistence(timeout: timeout), target.isHittable else { return false }
        target.tap()
        pause(0.6)
        return true
    }

    /// Queues the draft through the "Add to Queue" item of Send's long-press menu; false when Send or the item is missing.
    @discardableResult
    func addToQueueFromSend(timeout: TimeInterval = 5) -> Bool {
        let send = app.buttons["composer.send"]
        guard send.waitForExistence(timeout: timeout) else { return false }
        send.press(forDuration: 1.0)
        return tapIfPresent(app.buttons["composer.addToQueue"], timeout: timeout)
    }

    /// Opens a main tab and waits for its first screen to show.
    func openTab(_ name: String) {
        let tab = tabButton(name)
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(name) is missing")
        for _ in 0..<5 {
            tab.tap()
            if UITestSupport.waitUntil(timeout: 2, { tab.isSelected }) { break }
        }
        pause(1.2)
    }

    /// A main tab's button: the `tab.<name>` identifier MainTabView puts on the tab, and, when the tab bar does not expose
    /// it (the 27.2 floating bar sometimes shows its buttons by label only: 'Chats', 'Bots', …), the button of that label.
    /// Inside a pushed chat there is no bar.
    func tabButton(_ name: String) -> XCUIElement {
        let byIdentifier = app.tab(name)
        if byIdentifier.waitForExistence(timeout: 2) { return byIdentifier }
        let labels = ["chats": "Chats", "bots": "Bots", "scheduled": "Schedules", "settings": "Settings"]
        return app.tabBars.buttons[labels[name] ?? name]
    }

    /// Taps the first button of a sheet or alert that closes it.
    func closeSheet() {
        for label in ["Done", "Close", "Cancel", "OK"] {
            let button = app.buttons[label].firstMatch
            if button.exists, button.isHittable {
                button.tap()
                pause(0.9)
                return
            }
        }
        // No button: the sheet is a card, drag it down from its top edge.
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        pause(0.9)
    }

    /// Dismisses a menu or popover by tapping outside it.
    func tapAway() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.62)).tap()
        pause(0.7)
    }

    /// Leaves the chat list's search (the field row's own close circle).
    func closeSearch() {
        _ = tapIfPresent(app.buttons["chats.searchClose"], timeout: 3)
        pause(0.8)
    }

    /// Pops pushed screens until the tab's root shows `rootIdentifier`.
    func popToRoot(_ rootIdentifier: String) {
        for _ in 0..<6 {
            // A sheet left open by the screen before (the artifacts list) covers the chat's back button.
            let done = app.buttons["artifacts.done"]
            if done.exists, done.isHittable {
                done.tap()
                pause(0.9)
            }
            if element(rootIdentifier).exists, element(rootIdentifier).isHittable { return }
            dragKeyboardAway()
            var back = app.buttons["BackButton"].firstMatch
            if !back.exists { back = app.navigationBars.buttons.element(boundBy: 0) }
            guard back.exists, back.isHittable else { return }
            back.tap()
            pause(0.9)
        }
    }

    /// Pops pushed screens until the navigation bar of the tab's root (its title) shows with the tab bar.
    func popToNavigationRoot(_ title: String) {
        for _ in 0..<6 {
            if app.navigationBars[title].exists, app.tabBars.firstMatch.exists, app.tabBars.firstMatch.isHittable { return }
            dragKeyboardAway()
            var back = app.buttons["BackButton"].firstMatch
            if !back.exists { back = app.navigationBars.buttons.element(boundBy: 0) }
            guard back.exists, back.isHittable else { return }
            back.tap()
            pause(0.9)
        }
    }

    /// Focuses a text input (a tap is sometimes swallowed while the screen settles) and types `text`.
    func type(_ text: String, into field: XCUIElement, _ what: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10), "\(what) is missing")
        var focused = false
        for _ in 0..<5 {
            field.tap()
            pause(0.7)
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) == true || app.keyboards.firstMatch.exists {
                focused = true
                break
            }
        }
        XCTAssertTrue(focused, "no keyboard focus in \(what)")
        field.typeText(text)
        pause(0.5)
    }

    /// The keyboard goes by a drag from the transcript down past it (interactive dismissal).
    func dragKeyboardAway() {
        guard app.keyboards.firstMatch.exists else { return }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2))
        from.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.98)))
        pause(0.8)
    }

    /// One drag of the reader's finger across the window (a coordinate drag: `swipeUp()` did not scroll in landscape on the
    /// 27.2 simulator). `up` moves the content up (towards the end of a list).
    func scroll(up: Bool, fast: Bool = true, in target: XCUIElement? = nil) {
        let area = target ?? app.windows.firstMatch
        let from = area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.75 : 0.25))
        let to = area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.25 : 0.75))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: fast ? .fast : .slow, thenHoldForDuration: 0.1)
        pause(0.5)
    }

    /// Scrolls until the rows with `rowPrefix` stop moving (the end of a list). Without a prefix: until the window's picture
    /// stops changing.
    func scrollToEnd(rowPrefix: String? = nil, maxSwipes: Int = 16) {
        var last = ""
        for _ in 0..<maxSwipes {
            scroll(up: true)
            let now = scrollSignature(rowPrefix)
            if now == last { return }
            last = now
        }
    }

    func scrollToTop(rowPrefix: String? = nil, maxSwipes: Int = 16) {
        var last = ""
        for _ in 0..<maxSwipes {
            scroll(up: false)
            let now = scrollSignature(rowPrefix)
            if now == last { return }
            last = now
        }
    }

    private func scrollSignature(_ rowPrefix: String?) -> String {
        guard let rowPrefix else { return String(app.windows.firstMatch.screenshot().pngRepresentation.hashValue) }
        return app.elements(withIdentifierPrefix: rowPrefix).allElementsBoundByIndex
            .compactMap { try? $0.snapshot() }
            .map { "\($0.identifier)@\(Int($0.frame.minY))" }
            .joined(separator: ",")
    }

    // MARK: Findings

    /// A finding about the app (not the harness): appended to `audit-<tag>-defects.txt` and attached to the result.
    func defect(_ text: String) {
        let line = "\(name) [\(isLandscape ? "landscape" : "portrait")]: \(text)\n"
        let path = "\(Self.screens)/audit-\(Self.tag)-defects.txt"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            handle.closeFile()
        } else {
            try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
        }
        XCTContext.runActivity(named: "DEFECT \(text)") { _ in }
    }

    /// After a scroll to the end: the last row must clear the floating tab bar.
    func checkClearsTabBar(rowPrefix: String, _ what: String) {
        let screenHeight = app.windows.firstMatch.frame.height
        let rows = app.elements(withIdentifierPrefix: rowPrefix).allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty && $0.frame.minY < screenHeight }
        let bar = app.tabBars.firstMatch
        guard let last = rows.max(by: { $0.frame.maxY < $1.frame.maxY }), bar.exists else {
            return defect("\(what): no row or no tab bar to compare")
        }
        if last.frame.maxY > bar.frame.minY + 1 {
            defect("\(what): the last row ends at \(Int(last.frame.maxY)) pt, under the tab bar that starts at \(Int(bar.frame.minY)) pt")
        }
    }

    private func recordFailureContext() {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.lifetime = .keepAlways
        add(tree)
        let path = "\(Self.screens)/audit-\(Self.tag)-FAILED-\(name.replacingOccurrences(of: " ", with: "_")).txt"
        try? app.debugDescription.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
