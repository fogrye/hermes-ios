import XCTest

/// Drives a real turn against the live test dashboard (see `UITestSupport.launchSignedIn`: one sign-in per run).
final class ChatFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Taps `target` until `expected` appears: the first tap after a launch or a screen change is sometimes swallowed
    /// by the simulator, and a tap on an element that is still animating in is lost.
    @MainActor
    private func tap(_ target: XCUIElement, until expected: XCUIElement, attempts: Int = 4, timeout: TimeInterval = 4) -> Bool {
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

    @MainActor
    func testNewChatSendsMessageAndStreamsReply() throws {
        let app = UITestSupport.launchSignedIn()

        let newChat = app.element("chats.new")
        XCTAssertTrue(newChat.waitForExistence(timeout: 20), "chat list should show the New session button")
        let composer = app.element("composer.text")
        XCTAssertTrue(tap(newChat, until: composer), "composer text field should appear")
        XCTAssertTrue(app.buttons["composer.dictate"].exists, "an empty idle composer offers dictation")

        composer.tap()
        composer.typeText("Reply with exactly: pong")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "typing swaps dictate for send")
        send.tap()

        // A fast reply makes the Stop button transient, so the reply itself is the assertion.
        let reply = app.staticTexts.matching(
            NSPredicate(format: "identifier == 'chat.message.assistant' AND label CONTAINS[c] 'pong'")
        ).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 120), "an assistant row containing 'pong' should appear")

        XCTAssertTrue(
            app.buttons["composer.dictate"].waitForExistence(timeout: 60),
            "after the turn the composer returns to the idle state"
        )
    }

    /// A finished tool row expands on tap (ARGUMENTS / RESULT) and collapses again.
    @MainActor
    func testToolRowExpandsAndCollapses() throws {
        let app = UITestSupport.launchSignedIn()
        let newChat = app.element("chats.new")
        XCTAssertTrue(newChat.waitForExistence(timeout: 20))
        let composer = app.element("composer.text")
        XCTAssertTrue(tap(newChat, until: composer), "composer text field should appear")
        composer.tap()
        composer.typeText("Use the terminal tool to run exactly this command and nothing else: echo hi")
        app.buttons["composer.send"].tap()

        let tool = app.buttons.matching(identifier: "chat.tool").firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 120), "a tool row should appear")
        let finished = app.buttons.matching(
            NSPredicate(format: "identifier == 'chat.tool' AND label BEGINSWITH 'Ran'")
        ).firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 90), "the tool call should finish (\"Ran …\")")

        let arguments = app.staticTexts["ARGUMENTS"]
        XCTAssertTrue(tap(tool, until: arguments, attempts: 3, timeout: 3), "tapping the tool row expands it")
        tool.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(arguments.waitForNonExistence(timeout: 5), "tapping again collapses it")
        XCTAssertTrue(app.buttons["composer.dictate"].waitForExistence(timeout: 90), "after the turn the composer is idle again")
    }
}
