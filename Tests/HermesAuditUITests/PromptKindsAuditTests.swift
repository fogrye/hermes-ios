import XCTest

/// The gateway's prompt kinds beyond approval and clarify, driven through real turns of the mock provider (scenarios
/// `mcpenable`, `sudoask`, `secretask`, `futureask` of `scripts/mock/mock_provider.py`): each card in both orientations,
/// answered, with the checks that matter for it (no height change after the first paint, a masked value is never shown
/// again, the Chats list marks the waiting chat).
final class PromptKindsAuditTests: AuditCase {
    private static let secretValue = "hunter2-audit-value"

    /// The card's frame must not move or change size after it is on screen (the app's "no layout shift" rule).
    private func assertStable(_ identifier: String, _ what: String) {
        let card = element(identifier)
        XCTAssertTrue(card.waitForExistence(timeout: 20), "\(what) did not appear")
        pause(0.8)
        let first = card.frame
        for _ in 0..<6 {
            pause(0.4)
            let now = card.frame
            if abs(now.height - first.height) > 0.5 || abs(now.minY - first.minY) > 0.5 {
                defect("\(what) moved after the first paint: \(first) then \(now)")
                layoutFault(if: true, "\(what) moved after the first paint: \(first) then \(now)")
                return
            }
        }
    }

    func testMcpEnable() throws {
        expect("mcp-card", "mcp-chats-waiting", "mcp-done")
        launch()
        startNewChat()
        send("mcpenable please")
        assertStable("chat.connection", "the connection card")
        XCTAssertTrue(app.buttons["connection.approve.audit-mcp"].exists, "the Enable button is missing")
        inBothOrientations {
            dragKeyboardAway()
            pause(0.6)
            snap("mcp-card")
            // The chat waits: its row in the Chats list says so.
            popToRoot("chats.list")
            let row = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS[c] 'Waiting for your answer'")
            ).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), "the Chats list does not mark the chat as waiting")
            snap("mcp-chats-waiting")
            row.tap()
            XCTAssertTrue(element("chat.connection").waitForExistence(timeout: 15), "the card is gone after reopening the chat")
            pause(1.0)
        }
        tap(app.buttons["connection.approve.audit-mcp"], "the Enable button")
        waitForReply(timeout: 90)
        XCTAssertFalse(element("chat.connection").exists, "the card stays after the operation settled")
        inBothOrientations {
            jumpToEnd()
            snap("mcp-done")
        }
    }

    func testSudoPassword() throws {
        try maskedFlow(prompt: "sudoask please", shot: "sudo")
    }

    func testSecretValue() throws {
        try maskedFlow(prompt: "secretask please", shot: "secret")
    }

    /// Card in both orientations; the value is typed upright (the field only exposes dots), the rotation keeps it, it goes
    /// out from landscape and is nowhere in the chat afterwards.
    private func maskedFlow(prompt: String, shot: String) throws {
        expect("\(shot)-card", "\(shot)-typed", "\(shot)-answered")
        launch()
        startNewChat()
        send(prompt)
        assertStable("chat.input", "the \(shot) card")
        inBothOrientations {
            dragKeyboardAway()
            pause(0.6)
            snap("\(shot)-card")
        }
        rotate(landscape: false)
        let secure = element("chat.input").secureTextFields.firstMatch
        XCTAssertTrue(secure.waitForExistence(timeout: 10), "the masked field is missing")
        secure.tap()
        pause(0.8)
        secure.typeText(Self.secretValue)
        pause(0.5)
        XCTAssertFalse(((secure.value as? String) ?? "").contains("hunter2"), "the field shows what was typed")
        // XCUITest's screenshot leaves secure text out (the field looks empty); `simctl io screenshot` shows the dots.
        dragKeyboardAway()
        snap("\(shot)-typed")
        rotate(landscape: true)
        snap("\(shot)-typed")
        tap(app.buttons["input.send"], "Send")
        waitForReply(timeout: 90)
        assertNoSecret()
        jumpToEnd()
        snap("\(shot)-answered")
        rotate(landscape: false)
        snap("\(shot)-answered")
    }

    func testGenericCardForAnUnknownRequest() throws {
        expect("generic-card", "generic-done")
        launch()
        startNewChat()
        send("futureask please")
        assertStable("chat.other", "the generic card")
        inBothOrientations {
            dragKeyboardAway()
            pause(0.6)
            snap("generic-card")
        }
        type("yes, go ahead", into: element("other.field"), "the answer field")
        dragKeyboardAway()
        tap(app.buttons["other.answer"], "Answer")
        waitForReply(timeout: 90)
        XCTAssertFalse(element("chat.other").exists, "the card stays after it was answered")
        inBothOrientations {
            jumpToEnd()
            snap("generic-done")
        }
    }

    /// What was typed into a masked field is nowhere on screen once it was sent.
    private func assertNoSecret() {
        let leaks = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", Self.secretValue, Self.secretValue)
        )
        XCTAssertEqual(leaks.count, 0, "the typed value shows in the chat")
    }
}
