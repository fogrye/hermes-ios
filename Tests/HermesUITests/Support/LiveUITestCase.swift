import XCTest

/// Base of every live UI test: picks the dashboard (read-only or the throwaway mutation target), launches through
/// `UITestSupport.launchOnTestServer`, and shares screenshots, failure attachments and navigation helpers.
@MainActor
class LiveUITestCase: XCTestCase {
    /// True for classes that create, edit or delete data or run model turns: they use `HERMES_UITEST_MUTATE_URL`.
    nonisolated class var mutates: Bool { false }
    /// True for classes that need a dashboard running with `approvals.mode: manual`.
    nonisolated class var needsManualApprovals: Bool { false }
    /// Prefix of the step screenshots written to `HERMES_UITEST_SCREENS`.
    nonisolated class var screenPrefix: String { "ui" }

    var app = XCUIApplication()
    /// The dashboard this class works against (validated in `setUp`).
    var server: String { (try? UITestSupport.requireServer(mutating: Self.mutates)) ?? "" }
    private var shots = 0

    override func setUpWithError() throws {
        continueAfterFailure = false
        _ = try UITestSupport.requireServer(mutating: Self.mutates)
        if Self.needsManualApprovals && !UITestSupport.manualApprovals {
            throw XCTSkip("Set TEST_RUNNER_HERMES_UITEST_MANUAL_APPROVALS=1 for a dashboard with approvals.mode: manual.")
        }
    }

    /// On failure, keep what the screen looked like and what the accessibility tree held: "element not found"
    /// alone cannot tell a login screen from an error state from a slow load.
    override func tearDown() async throws {
        if (testRun?.totalFailureCount ?? 0) > 0 {
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "screen-at-failure"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "hierarchy-at-failure"
            tree.lifetime = .keepAlways
            add(tree)
        }
    }

    /// Resets the app, signs in to the dashboard under test and returns the running app (also stored in `app`).
    @discardableResult
    func launchOnTestServer(file: StaticString = #filePath, line: UInt = #line) throws -> XCUIApplication {
        app = try UITestSupport.launchOnTestServer(server: server, file: file, line: line)
        return app
    }

    /// Writes the screen to `HERMES_UITEST_SCREENS` as `<prefix>-NN-<name>.png` and attaches it to the result.
    func shot(_ name: String) {
        shots += 1
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let directory = UITestSupport.screens
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let file = String(format: "%@/%@-%02d-%@.png", directory, Self.screenPrefix, shots, name)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: file))
    }

    func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists { back.tap() }
    }

    /// Taps `target` until `expected` appears: the first tap after a launch or a screen change is sometimes swallowed
    /// by the simulator, and a tap on an element that is still animating in is lost.
    func tap(_ target: XCUIElement, until expected: XCUIElement, attempts: Int = 4, timeout: TimeInterval = 4) -> Bool {
        for _ in 0..<attempts {
            if expected.exists { return true }
            if target.waitForExistence(timeout: 10) {
                // Tap by coordinate: `tap()` on a not-yet-hittable element (list still animating) is dropped.
                target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            if expected.waitForExistence(timeout: timeout) { return true }
        }
        return expected.exists
    }

    /// Opens a new chat from the chat list and returns its composer.
    @discardableResult
    func startChat(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let newChat = app.element("chats.new")
        XCTAssertTrue(newChat.waitForExistence(timeout: 20), "chat list should show the New session button", file: file, line: line)
        let composer = app.element("composer.text")
        XCTAssertTrue(tap(newChat, until: composer), "composer text field should appear", file: file, line: line)
        return composer
    }

    /// Opens a new chat and sends `prompt`.
    func startChat(sending prompt: String, file: StaticString = #filePath, line: UInt = #line) {
        let composer = startChat(file: file, line: line)
        composer.tap()
        composer.typeText(prompt)
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "typing swaps dictate for send", file: file, line: line)
        send.tap()
    }
}
