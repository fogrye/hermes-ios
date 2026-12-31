import XCTest

/// The chat header's title card and the line under the title.
@MainActor
final class ChatTitleAuditTests: AuditCase {
    /// The header: the agent alone when idle, the empty new chat's blank line, and the full-title card with its actions.
    private func openCard() {
        dragKeyboardAway()
        tap(element("chat.title"), "the chat title")
    }

    func testChatTitle() throws {
        expect("title-new-chat", "title-new-chat-sent", "title-idle", "title-card", "title-card-pinned",
               "title-card-rename", "title-card-move", "title-long-header", "title-chats-list")
        launch()
        inBothOrientations {
            startNewChat()
            snap("title-new-chat")
            send("Nous release notes and what they mean for Desktop 1.4 and the iOS app, a very long title for a chat")
            snap("title-new-chat-sent")
            waitForReply()
            // The mock turn keeps running a few seconds after its reply shows: the idle header is shot once it ends.
            _ = UITestSupport.waitUntil(timeout: 60) { !self.app.buttons["composer.stop"].exists }
            pause(1.0)
            snap("title-idle")
            // The mock names the chat; a long title of our own shows the wrapped card.
            openCard()
            tap(app.buttons["chat.menu.rename"].firstMatch, "Rename in the card", timeout: 5)
            let field = app.alerts.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "the rename field is missing")
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
            field.typeText("Nous release notes and what they mean for Desktop 1.4 and the iOS app")
            snap("title-card-rename")
            tap(app.alerts.buttons["Rename"].firstMatch, "Rename")
            pause(1.5)
            snap("title-long-header")
            openCard()
            XCTAssertTrue(element("chat.titleCard.title").waitForExistence(timeout: 5), "the title card did not open")
            pause(0.8)
            snap("title-card")
            tap(app.buttons["chat.menu.pin"].firstMatch, "Pin in the card", timeout: 5)
            pause(1.0)
            openCard()
            pause(0.8)
            snap("title-card-pinned")
            tap(app.buttons["chat.menu.pin"].firstMatch, "Unpin in the card", timeout: 5)
            pause(1.0)
            openCard()
            tap(app.buttons["chat.menu.move"].firstMatch, "Move in the card", timeout: 5)
            XCTAssertTrue(
                UITestSupport.waitUntil(timeout: 8) { !self.element("chat.titleCard.title").exists }, "Move did not leave the title card"
            )
            pause(1.0)
            snap("title-card-move")
            if !tapIfPresent(app.buttons["Cancel"].firstMatch, timeout: 2) { app.swipeDown(velocity: .fast) }
            pause(0.8)
            // The renamed chat is a 2-line title in the list.
            tapAway()
            popToNavigationRoot("Chats")
            pause(1.0)
            snap("title-chats-list")
        }
    }
}
