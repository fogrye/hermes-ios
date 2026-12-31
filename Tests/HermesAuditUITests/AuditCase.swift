import XCTest

/// Base of the landscape screenshot audit (`scripts/landscape-audit.sh`). One test method is one screen (or a few of the same
/// area): it navigates by accessibility identifiers, takes the shot in portrait, turns the phone to landscape, takes it
/// again, and turns back. The app signs in at launch with `HERMES_UITEST_TOKEN` (a Debug-only launch hook), so nothing is
/// ever typed to get in.
///
/// Environment (the script forwards it as `TEST_RUNNER_…`): `HERMES_AUDIT_SERVER`, `HERMES_AUDIT_TOKEN`,
/// `HERMES_AUDIT_TAG` (`<device>-<ios>-<appearance>`; without the appearance when both are shot), `HERMES_AUDIT_APPEARANCES`
/// (`both`: every shot is taken in light and in dark), `HERMES_AUDIT_SCREENS` (output folder), `HERMES_AUDIT_HOME` (the
/// dashboard's isolated `HERMES_HOME`).
///
/// A screen that cannot be reached, or that shows a layout fault a user would see (a field under the keyboard, a row under
/// the tab bar), fails its method. `audit-<tag>-defects.txt` holds notes only: they fail nothing.
@MainActor
class AuditCase: XCTestCase {
    nonisolated private static let environment = ProcessInfo.processInfo.environment
    nonisolated static let server = environment["HERMES_AUDIT_SERVER"] ?? ""
    nonisolated static let token = environment["HERMES_AUDIT_TOKEN"] ?? ""
    nonisolated static let tag = environment["HERMES_AUDIT_TAG"] ?? "dev"
    nonisolated static let screens = environment["HERMES_AUDIT_SCREENS"] ?? "/tmp/hermes-ios/screens"
    nonisolated static let bothAppearances = environment["HERMES_AUDIT_APPEARANCES"] == "both"

    var app = XCUIApplication()
    /// Extra launch environment for the next `launch` (a scenario that needs a debug hook, e.g. the scripted voice input).
    var extraLaunchEnvironment: [String: String] = [:]
    /// The orientation the next shot is named after.
    private(set) var isLandscape = false
    /// Names of the shots this method promised (`expect`); tearDown fails the method when one is missing.
    private var promised: [String] = []
    private var taken: Set<String> = []
    /// The last message `send` sent and the transcript rows of the user's messages that were there before it.
    var lastSent: (text: String, earlierRows: Set<String>)?

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(Self.server.isEmpty, "Run through scripts/landscape-audit.sh (HERMES_AUDIT_SERVER is not set).")
        try? FileManager.default.createDirectory(atPath: Self.screens, withIntermediateDirectories: true)
        // Only a test that crashed can have left it on its side.
        MainActor.assumeIsolated { Self.standUpright() }
        // A system alert (notifications, Save Password, local network) must never cover a screen being shot.
        addUIInterruptionMonitor(withDescription: "system alerts") { alert in
            MainActor.assumeIsolated {
                let labels = ["Not Now", "Don’t Allow", "Don't Allow", "Cancel", "Allow", "OK"]
                for label in labels where alert.buttons[label].firstMatch.exists {
                    alert.buttons[label].firstMatch.tap()
                    return true
                }
                return false
            }
        }
    }

    override func tearDown() async throws {
        if (testRun?.failureCount ?? 0) > 0 { recordFailureContext() }
        let missing = promised.filter { !taken.contains($0) }
        if testRun?.failureCount == 0, !missing.isEmpty { XCTFail("shots promised but not taken: \(missing)") }
        Self.standUpright()
        if Self.bothAppearances { XCUIDevice.shared.appearance = .light }
    }

    /// Turns the phone back to portrait when a test left it on its side. Setting it when it is already upright costs seconds
    /// all the same (XCTest waits for the app and the home screen to go idle; after a boot that took the first test nearly
    /// three minutes on a CI runner).
    static func standUpright() {
        if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    }

    // MARK: Launch

    /// Launches the app on a clean slate. `signedIn` consumes the token at launch; without it the login screen shows.
    /// `reset: false` keeps whatever account and caches the previous launch left (the offline screens).
    @discardableResult
    func launch(signedIn: Bool = true, reset: Bool = true) -> XCUIApplication {
        if Self.bothAppearances { XCUIDevice.shared.appearance = .light }
        for attempt in 0..<2 {
            app = XCUIApplication()
            if reset { app.launchArguments += ["-HermesResetState", "YES"] }
            app.launchEnvironment["HERMES_UITEST_SERVER"] = Self.server
            for (key, value) in extraLaunchEnvironment { app.launchEnvironment[key] = value }
            if signedIn, reset { app.launchEnvironment["HERMES_UITEST_TOKEN"] = Self.token }
            app.launch()
            let landmark = signedIn ? app.element("chats.list") : app.textFields["login.url"]
            if landmark.appears(40) { break }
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

    /// Promises shots of a screen that is only shot upright.
    func expectPortrait(_ names: String...) {
        promised += names.map { "\($0)-portrait" }
    }

    /// Promises shots that exist on a phone on its side only.
    func expectLandscape(_ names: String...) {
        promised += names.map { "\($0)-landscape" }
    }

    /// Writes the screen as `audit-<tag>-<name>-<portrait|landscape>.png` (the raw buffer; the script turns landscape upright).
    /// With both appearances the light shot is followed by a dark one of the same state, each under its appearance's name.
    func snap(_ name: String, settle: TimeInterval = 0.5) {
        pause(settle)
        let orientation = isLandscape ? "landscape" : "portrait"
        let light = XCUIScreen.main.screenshot()
        if Self.bothAppearances {
            write(light, "\(Self.tag)-light-\(name)-\(orientation)")
            XCUIDevice.shared.appearance = .dark
            let dark = redrawn(from: light)
            write(dark, "\(Self.tag)-dark-\(name)-\(orientation)")
            XCUIDevice.shared.appearance = .light
            _ = redrawn(from: dark)
        } else {
            write(light, "\(Self.tag)-\(name)-\(orientation)")
        }
        taken.insert("\(name)-\(orientation)")
    }

    /// The app turns dark and light again when told to; otherwise every "dark" shot would be a light one under a dark name.
    /// (A new simulator ignores the switch until `simctl ui <udid> appearance dark` was used on it; the script does that.)
    func assertAppearanceSwitches() {
        let light = XCUIScreen.main.screenshot()
        XCUIDevice.shared.appearance = .dark
        let dark = redrawn(from: light)
        XCUIDevice.shared.appearance = .light
        _ = redrawn(from: dark)
        XCTAssertGreaterThan(difference(thumbnail(dark), thumbnail(light)), 40, "the app did not turn dark")
    }

    private func write(_ screenshot: XCUIScreenshot, _ name: String) {
        let path = "\(Self.screens)/audit-\(name).png"
        do {
            try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: path))
        } catch {
            XCTFail("could not write \(path): \(error)")
        }
    }

    /// The screen once it has redrawn after an appearance change: it differs from `old` and two looks in a row agree. Compared
    /// as a small grey thumbnail, so a blinking caret or a spinner does not count. A screen that is the same in both
    /// appearances (a picture on black) is taken after the wait.
    private func redrawn(from old: XCUIScreenshot) -> XCUIScreenshot {
        let before = thumbnail(old)
        var shot = XCUIScreen.main.screenshot()
        var last = thumbnail(shot)
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            shot = XCUIScreen.main.screenshot()
            let now = thumbnail(shot)
            let settled = difference(now, last) < 0.5
            last = now
            if settled, difference(now, before) > 4 { break }
        }
        return shot
    }

    private func thumbnail(_ screenshot: XCUIScreenshot) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 40 * 80)
        pixels.withUnsafeMutableBytes { buffer in
            guard let image = screenshot.image.cgImage,
                let context = CGContext(
                    data: buffer.baseAddress, width: 40, height: 80, bitsPerComponent: 8, bytesPerRow: 40,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                )
            else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 40, height: 80))
        }
        return pixels
    }

    private func difference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        Double(zip(lhs, rhs).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(lhs.count)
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
        isLandscape = landscape
        if XCUIDevice.shared.orientation.isLandscape == landscape { return }
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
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
        XCTAssertTrue(target.appears(timeout), "\(what) is missing")
        if !target.isHittable { _ = UITestSupport.waitUntil(timeout: 4) { target.isHittable } }
        target.tap()
        pause(0.6)
    }

    @discardableResult
    func tapIfPresent(_ target: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        guard target.appears(timeout), target.isHittable else { return false }
        target.tap()
        pause(0.6)
        return true
    }

    /// Queues the draft through the "Add to Queue" item of Send's long-press menu; false when Send or the item is missing.
    @discardableResult
    func addToQueueFromSend(timeout: TimeInterval = 5) -> Bool {
        let send = app.buttons["composer.send"]
        guard send.appears(timeout) else { return false }
        send.press(forDuration: 1.0)
        return tapIfPresent(app.buttons["composer.addToQueue"], timeout: timeout)
    }

    /// Opens a main tab and waits for its first screen to show.
    func openTab(_ name: String) {
        let tab = tabButton(name)
        XCTAssertTrue(tab.appears(10), "tab \(name) is missing")
        for _ in 0..<5 {
            tab.tap()
            if UITestSupport.waitUntil(timeout: 2, { tab.isSelected }) { break }
        }
        XCTAssertTrue(tab.isSelected, "tab \(name) was not selected")
        pause(1.2)
    }

    /// A main tab's button: the `tab.<name>` identifier MainTabView puts on the tab, and, when the tab bar does not expose
    /// it (the 27.2 floating bar sometimes shows its buttons by label only: 'Chats', 'Bots', …), the button of that label.
    /// Inside a pushed chat there is no bar.
    func tabButton(_ name: String) -> XCUIElement {
        let byIdentifier = app.tab(name)
        if byIdentifier.appears(2) { return byIdentifier }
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
        XCTAssertTrue(field.appears(10), "\(what) is missing")
        var focused = false
        for _ in 0..<5 {
            field.tap()
            focused = UITestSupport.waitUntil(timeout: 1.5) {
                (field.value(forKey: "hasKeyboardFocus") as? Bool) == true || self.app.keyboards.firstMatch.exists
            }
            if focused { break }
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

    /// What stands where on screen, from one snapshot of the app (a screenshot never settled while a scroll indicator faded,
    /// and a query per element took a second each on CI).
    private func scrollSignature(_ rowPrefix: String?) -> String {
        screenNodes()
            .filter { node in rowPrefix.map { node.identifier.hasPrefix($0) } ?? !node.label.isEmpty }
            .map { "\($0.identifier)|\($0.label)@\(Int($0.frame.minY))" }
            .joined(separator: ",")
    }

    /// Every element of one snapshot of the app, in the order of the tree.
    func screenNodes() -> [any XCUIElementSnapshot] {
        guard let root = try? app.snapshot() else { return [] }
        var nodes: [any XCUIElementSnapshot] = []
        var queue: [any XCUIElementSnapshot] = [root]
        while let node = queue.popLast() {
            nodes.append(node)
            queue.append(contentsOf: node.children.reversed())
        }
        return nodes
    }

    /// Scrolls a form or list until `identifier` stands between the navigation bar and the tab bar; one snapshot per step.
    /// A target that is not in the tree (a lazy row) is looked for towards the top and then towards the end.
    func reveal(_ identifier: String) {
        var down = false
        var last = ""
        for _ in 0..<40 {
            let nodes = screenNodes()
            let height = app.windows.firstMatch.frame.height
            let top = nodes.filter { $0.elementType == .navigationBar }.map(\.frame.maxY).max() ?? 0
            let bottom = nodes.filter { $0.elementType == .tabBar }.map(\.frame.minY).min() ?? height
            if let frame = nodes.first(where: { $0.identifier == identifier })?.frame {
                if frame.midY > bottom - 4 {
                    scroll(up: true, fast: false)
                } else if frame.midY < top + 4 {
                    scroll(up: false, fast: false)
                } else {
                    return
                }
                continue
            }
            let signature = nodes.filter { !$0.label.isEmpty }.map { "\($0.label)@\(Int($0.frame.minY))" }.joined()
            if signature == last {
                if down { return }
                down = true
            }
            last = signature
            scroll(up: down, fast: !down)
        }
    }

    // MARK: Findings

    /// A layout fault measured on a screen the test reached (a field under the keyboard, a row under the tab bar): fails the
    /// test and is written to `audit-<tag>-faults.txt`, which tells the script to keep it red, not to run it again. A screen
    /// that could not be driven is an ordinary failure.
    func layoutFault(if broken: Bool, _ message: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        guard broken else { return }
        let text = message()
        // "-[Module.Class test]" or "-[Class test]" -> "Class/test", as the script names tests.
        let parts = name.dropFirst(2).dropLast().split(separator: " ")
        let test = "\(parts.first?.split(separator: ".").last ?? "")/\(parts.last ?? "")"
        append("\(test)\t\(text)\n", to: "faults")
        XCTFail(text, file: file, line: line)
    }

    private func append(_ line: String, to list: String) {
        let path = "\(Self.screens)/audit-\(Self.tag)-\(list).txt"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            handle.closeFile()
        } else {
            try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
        }
    }

    /// A note about the app that fails nothing: appended to `audit-<tag>-defects.txt` and attached to the result.
    func defect(_ text: String) {
        append("\(name) [\(isLandscape ? "landscape" : "portrait")]: \(text)\n", to: "defects")
        XCTContext.runActivity(named: "DEFECT \(text)") { _ in }
    }

    /// After a scroll to the end: the last row must clear the floating tab bar.
    func checkClearsTabBar(rowPrefix: String, _ what: String) {
        let screenHeight = app.windows.firstMatch.frame.height
        let rows = app.elements(withIdentifierPrefix: rowPrefix).allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty && $0.frame.minY < screenHeight }
        let bar = app.tabBars.firstMatch
        guard let last = rows.max(by: { $0.frame.maxY < $1.frame.maxY }), bar.exists else {
            return XCTFail("\(what): no row or no tab bar to compare")
        }
        layoutFault(
            if: last.frame.maxY > bar.frame.minY + 1,
            "\(what): the last row is under the tab bar (row \(last.frame), bar \(bar.frame))"
        )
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
