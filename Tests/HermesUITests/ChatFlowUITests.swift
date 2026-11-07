import XCTest

/// Real turns (model replies, a terminal command) against the throwaway mutation dashboard: they create chats there.
@MainActor
class ChatFlowUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }

    func testNewChatSendsMessageAndStreamsReply() throws {
        try launchOnTestServer()
        let composer = startChat()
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
    func testSendAnchorsTheMessageAndStreamingDoesNotMoveIt() throws {
        try launchOnTestServer()
        startChat(sending: "Without tools, write 12 numbered paragraphs of 4 sentences each about the sea.")

        let message = app.element("chat.message.user")
        XCTAssertTrue(message.waitForExistence(timeout: 20), "the sent message should appear")
        // The message rises as the reply fills in below it and lands right under the navigation bar. The jump button is
        // the sign that it has landed (it is only offered once nothing follows the reply any more): from there the
        // message must hold still. (Not "the frame is the same across two samples": the message rises in line-sized
        // steps, so two samples can fall on the same step.)
        XCTAssertTrue(
            app.buttons["chat.scrollToBottom"].waitForExistence(timeout: 90),
            "the sent message should land near the top of the screen as the reply fills in"
        )
        let anchoredY = message.frame.minY
        XCTAssertLessThan(anchoredY, app.frame.height * 0.3, "the landed message sits near the top of the screen")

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
    func testToolRowExpandsAndCollapses() throws {
        try launchOnTestServer()
        startChat(sending: "Use the terminal tool to run exactly this command and nothing else: echo hi")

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

    /// Long-pressing a reply selects its text in place (the system selection menu, with Look Up); there is no message
    /// menu and no "Select Text" sheet any more. The turn row under the reply copies the whole message.
    func testLongPressSelectsTextInPlaceAndTheTurnRowCopiesTheMessage() throws {
        try launchOnTestServer()
        startChat(sending: "Reply with exactly: pong")
        XCTAssertTrue(app.element("chat.message.assistant").waitForExistence(timeout: 120), "an assistant message should appear")
        XCTAssertTrue(app.buttons["composer.dictate"].waitForExistence(timeout: 60), "the turn finishes")
        // The newest assistant message is the one that is on screen.
        let all = app.descendants(matching: .any).matching(identifier: "chat.message.assistant")
        all.element(boundBy: max(0, all.count - 1)).press(forDuration: 1.2)
        let lookUp = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Look Up'")).firstMatch
        XCTAssertTrue(lookUp.waitForExistence(timeout: 5), "a long press selects the text in place")
        XCTAssertFalse(app.buttons["Select Text"].exists, "the Select Text menu item is gone")
        XCTAssertFalse(app.textViews["selectText.text"].exists, "and so is its sheet")
        shot("selection")

        let copy = app.buttons["chat.turn.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "the turn row offers Copy for the whole message")
        XCTAssertTrue(app.buttons["chat.turn.regenerate"].exists)
        XCTAssertTrue(app.buttons["chat.turn.branch"].exists)
        XCTAssertTrue(app.buttons["chat.turn.share"].exists)
        copy.tap()
        let copied = app.buttons.matching(NSPredicate(format: "identifier == 'chat.turn.copy' AND label == 'Copied'")).firstMatch
        XCTAssertTrue(copied.waitForExistence(timeout: 5), "Copy confirms with a checkmark")
    }

    /// Long-pressing a link in a reply shows the link menu (Open / Copy Link / Share Link); long-pressing the plain text
    /// next to it selects the text in place.
    func testLongPressOnALinkOffersCopyLink() throws {
        try launchOnTestServer()
        startChat(sending: "Without tools, reply with two markdown links: [Apple](https://apple.com) and https://example.com")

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

        // The text beside the link is selected in place.
        reply.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).press(forDuration: 1.2)
        let lookUp = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Look Up'")).firstMatch
        XCTAssertTrue(lookUp.waitForExistence(timeout: 5), "long press on plain text selects it")
        XCTAssertFalse(app.buttons["Copy Link"].exists)
    }
}
