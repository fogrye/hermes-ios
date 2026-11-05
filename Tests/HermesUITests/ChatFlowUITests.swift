import XCTest

/// Drives a real turn against the live test dashboard (see `UITestSupport.launchSignedIn`: one sign-in per run).
final class ChatFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testNewChatSendsMessageAndStreamsReply() throws {
        let app = UITestSupport.launchSignedIn()

        let newChat = app.element("chats.new")
        XCTAssertTrue(newChat.waitForExistence(timeout: 20), "chat list should show the New session button")
        newChat.tap()

        let composer = app.element("composer.text")
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "composer text field should appear")
        XCTAssertTrue(app.buttons["composer.dictate"].exists, "an empty idle composer offers dictation")

        composer.tap()
        composer.typeText("Reply with exactly: pong")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "typing swaps dictate for send")
        send.tap()

        XCTAssertTrue(
            app.buttons["composer.stop"].waitForExistence(timeout: 30),
            "while the turn runs the primary button becomes Stop"
        )

        let reply = app.staticTexts.matching(
            NSPredicate(format: "identifier == 'chat.message.assistant' AND label CONTAINS[c] 'pong'")
        ).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 120), "an assistant row containing 'pong' should appear")

        XCTAssertTrue(
            app.buttons["composer.dictate"].waitForExistence(timeout: 60),
            "after the turn the composer returns to the idle state"
        )
    }
}
