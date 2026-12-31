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
        // An empty snapshot says nothing about the rows that are there: wait for one that does.
        var nodes: [any XCUIElementSnapshot] = []
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) {
                nodes = self.screenNodes()
                return !nodes.isEmpty
            }, "no snapshot of the app before the send"
        )
        lastSent = (text, Set(transcriptRows(nodes).map(\.id)))
        type(text, into: element("composer.text"), "the composer")
        let button = app.buttons["composer.send"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the send button is missing")
        button.tap()
        pause(0.8)
    }

    /// Waits until the reply to the message `send` sent last is complete: an assistant block that was not there before the send
    /// (so it stands under every row that was, and under the new message when that is on screen), and no Stop. A long reply
    /// pushes the message off the screen, so the block is what is looked for. Not the turn's action row: it holds its space
    /// (invisible) from the first streamed word. The first turn also starts the server's gateway, which takes a minute on a
    /// loaded CI runner.
    func waitForReply(timeout: TimeInterval = 180) {
        guard let sent = lastSent else { return XCTFail("waitForReply without a message sent by `send`") }
        var replied = false
        let done = UITestSupport.waitUntil(timeout: timeout) {
            let nodes = self.screenNodes()
            // A failed snapshot has no Stop in it either: not yet.
            if nodes.isEmpty { return false }
            if !replied {
                let rows = self.transcriptRows(nodes)
                let floor = rows.filter { sent.earlierRows.contains($0.id) || $0.holds.contains("chat.message.user") }
                    .map(\.frame.maxY).max() ?? 0
                replied = rows.contains {
                    !sent.earlierRows.contains($0.id) && $0.holds.contains("chat.message.assistant") && $0.frame.minY >= floor - 1
                }
            }
            return replied && !nodes.contains { $0.identifier == "composer.stop" }
        }
        XCTAssertTrue(done, replied ? "the reply did not finish" : "no reply to '\(sent.text)' showed")
        pause(0.8)
    }

    /// The transcript's rows on screen, each with the identifiers of what is in it.
    private func transcriptRows(_ nodes: [any XCUIElementSnapshot]) -> [(id: String, holds: Set<String>, frame: CGRect)] {
        nodes.filter { $0.identifier.hasPrefix("transcript.row.") }.map { row in
            var holds: Set<String> = []
            var queue: [any XCUIElementSnapshot] = [row]
            while let node = queue.popLast() {
                holds.insert(node.identifier)
                queue.append(contentsOf: node.children)
            }
            return (row.identifier, holds, row.frame)
        }
    }

    /// Where "the docs" stands in the link chat's reply ("See the docs and …"): on its first line, after "See ". The middle of
    /// the text is the gap between its two lines.
    func linkPoint(in reply: XCUIElement) -> XCUICoordinate {
        reply.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 64, dy: 10))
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
