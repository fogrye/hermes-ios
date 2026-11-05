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

    /// A send anchors the new message near the top of the transcript, and the reply streaming below it never moves it;
    /// the jump-to-latest button is offered while the reply runs past the bottom edge.
    @MainActor
    func testSendAnchorsTheMessageAndStreamingDoesNotMoveIt() throws {
        let app = UITestSupport.launchSignedIn()
        let newChat = app.element("chats.new")
        XCTAssertTrue(newChat.waitForExistence(timeout: 20))
        let composer = app.element("composer.text")
        XCTAssertTrue(tap(newChat, until: composer), "composer text field should appear")
        composer.tap()
        composer.typeText("Without tools, write 12 numbered paragraphs of 4 sentences each about the sea.")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()

        let message = app.element("chat.message.user")
        XCTAssertTrue(message.waitForExistence(timeout: 20), "the sent message should appear")
        // Let the scroll to the top settle.
        let settled = UITestSupport.waitUntil(timeout: 5) { message.frame.minY < app.frame.height * 0.3 }
        XCTAssertTrue(settled, "the sent message should sit near the top of the screen, not at the bottom")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let anchoredY = message.frame.minY

        // Follow the reply until the turn ends (the composer goes back to dictation): the message must not move.
        var sawJumpButton = false
        var largestMove: CGFloat = 0
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            largestMove = max(largestMove, abs(message.frame.minY - anchoredY))
            if app.buttons["chat.scrollToBottom"].exists { sawJumpButton = true }
            if app.buttons["composer.dictate"].exists { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertLessThanOrEqual(largestMove, 1, "streaming must not move the reading position")
        XCTAssertTrue(sawJumpButton, "a reply running past the bottom edge offers the jump-to-latest button")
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

    /// Long-pressing an assistant message (a stored chat, no model call) shows the compact preview and the menu
    /// Copy / Select Text / Share; "Select Text" opens the full text in a sheet, "Copy" dismisses the menu.
    @MainActor
    func testLongPressOnAMessageOffersCopySelectTextAndShare() throws {
        let app = UITestSupport.launchSignedIn()
        let row = app.elements(withIdentifierPrefix: "chat.row.").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "the chat list should show a stored chat")
        let message = app.element("chat.message.assistant")
        XCTAssertTrue(tap(row, until: message, attempts: 4, timeout: 15), "an assistant message should be on screen")
        // The transcript opens at its end: the newest assistant message is the one that is on screen.
        func lastMessage() -> XCUIElement {
            let all = app.descendants(matching: .any).matching(identifier: "chat.message.assistant")
            return all.element(boundBy: max(0, all.count - 1))
        }

        lastMessage().press(forDuration: 1.2)
        let copy = app.buttons["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "long press shows the menu")
        XCTAssertTrue(app.buttons["Select Text"].exists)
        XCTAssertTrue(app.buttons["Share"].exists)

        app.buttons["Select Text"].tap()
        XCTAssertTrue(app.textViews["selectText.text"].waitForExistence(timeout: 5), "the sheet shows the full selectable text")
        app.buttons["selectText.done"].tap()
        XCTAssertTrue(app.textViews["selectText.text"].waitForNonExistence(timeout: 5))

        lastMessage().press(forDuration: 1.2)
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 5), "Copy closes the menu")
    }

    /// Long-pressing a link in a reply shows the link menu (Open / Copy Link / Share Link), not the message menu;
    /// long-pressing the plain text next to it still shows the message menu.
    @MainActor
    func testLongPressOnALinkOffersCopyLink() throws {
        let app = UITestSupport.launchSignedIn()
        let newChat = app.element("chats.new")
        XCTAssertTrue(newChat.waitForExistence(timeout: 20))
        let composer = app.element("composer.text")
        XCTAssertTrue(tap(newChat, until: composer), "composer text field should appear")
        composer.tap()
        composer.typeText("Without tools, reply with two markdown links: [Apple](https://apple.com) and https://example.com")
        app.buttons["composer.send"].tap()

        let reply = app.staticTexts.matching(
            NSPredicate(format: "identifier == 'chat.message.assistant' AND label CONTAINS[c] 'Apple'")
        ).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 120), "the reply with the links should appear")
        XCTAssertTrue(app.buttons["composer.dictate"].waitForExistence(timeout: 60), "the turn finishes")

        let link = app.links["Apple"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the reply exposes its link")
        link.press(forDuration: 1.2)
        let copyLink = app.buttons["Copy Link"]
        XCTAssertTrue(copyLink.waitForExistence(timeout: 5), "long press on a link shows the link menu")
        XCTAssertTrue(app.buttons["Open"].exists)
        XCTAssertTrue(app.buttons["Share Link"].exists)
        XCTAssertFalse(app.buttons["Select Text"].exists, "the message menu does not appear over a link")
        copyLink.tap()
        XCTAssertTrue(copyLink.waitForNonExistence(timeout: 5), "Copy Link closes the menu")

        // The text beside the link still belongs to the message menu.
        reply.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Select Text"].waitForExistence(timeout: 5), "long press on plain text shows the message menu")
        XCTAssertFalse(app.buttons["Copy Link"].exists)
    }
}
