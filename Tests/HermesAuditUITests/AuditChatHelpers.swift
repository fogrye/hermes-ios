import XCTest

/// Opening, starting and driving chats for the audit.
extension AuditCase {
    /// Opens the seeded chat whose row mentions `keyword` (the prompt it was seeded with).
    func openChat(_ keyword: String) {
        popToRoot("chats.list")
        if !element("chats.list").exists { openTab("chats") }
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list is missing")
        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS[c] %@", keyword)
        ).firstMatch
        scrollToTop(rowPrefix: "chat.row.")
        var seen = Set<String>()
        for _ in 0..<24 {
            if row.exists, row.isHittable {
                row.tap()
                // The "not available offline" page has no transcript: it counts as opened too.
                let opened = UITestSupport.waitUntil(timeout: 40) {
                    self.element("chat.transcript").exists || self.element("chat.offline").exists
                }
                XCTAssertTrue(opened, "the chat '\(keyword)' did not open")
                pause(2.0)
                return
            }
            for candidate in app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.row.'")).allElementsBoundByIndex {
                seen.insert(candidate.label)
            }
            scroll(up: true, fast: false)
            pause(0.4)
        }
        XCTFail("no chat row for '\(keyword)'; saw \(seen.sorted())")
    }

    /// Starts an empty chat from the Chats list and waits for its composer.
    func startNewChat() {
        popToRoot("chats.list")
        if !element("chats.list").exists { openTab("chats") }
        tap(element("chats.new"), "the new chat button")
        XCTAssertTrue(element("composer.text").waitForExistence(timeout: 10), "the composer did not appear")
        pause(1.0)
    }

    /// Types `text` in the composer and taps Send.
    func send(_ text: String) {
        type(text, into: element("composer.text"), "the composer")
        let button = app.buttons["composer.send"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the send button is missing")
        button.tap()
        pause(0.8)
    }

    /// Waits until the reply is complete: it has text and Stop is gone. Not the turn's action row: it holds its space (invisible)
    /// from the first streamed word, and under a long reply it is off the screen. The first turn also starts the server's
    /// gateway, which takes a minute on a loaded CI runner.
    func waitForReply(timeout: TimeInterval = 180) {
        // Stop shows a moment after the send; a short reply may already be over.
        _ = element("composer.stop").waitForExistence(timeout: 3)
        let done = UITestSupport.waitUntil(timeout: timeout) {
            self.element("chat.message.assistant").exists && !self.element("composer.stop").exists
        }
        XCTAssertTrue(done, "the reply did not finish")
        pause(0.8)
    }

    /// Opens a chat header menu entry (`chat.menu.<name>`).
    func chatMenu(_ entry: String) {
        tap(element("chat.menu"), "the chat options button")
        tap(app.buttons["chat.menu.\(entry)"].firstMatch, "the \(entry) menu entry", timeout: 5)
        pause(1.0)
    }

    /// Back to the transcript's end (the arrow shows when the reader is away from it).
    func jumpToEnd() {
        // After a rotation the arrow takes a moment to show; one tap is not always taken while the view settles, so the arrow
        // is tapped until it is gone (on its side the "end" shot of the long chat was the top of it: the arrow was still there).
        pause(0.8)
        for _ in 0..<3 {
            guard tapIfPresent(element("chat.scrollToBottom"), timeout: 2.5) else { break }
            pause(1.0)
        }
        pause(0.6)
    }
}
