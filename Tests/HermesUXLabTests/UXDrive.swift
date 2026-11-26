// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Driving the chat screen quickly and sloppily, the way a hurried thumb does.
extension UXCase {
    // MARK: Elements

    var composerField: XCUIElement { app.element("composer.text") }
    var stopButton: XCUIElement { app.buttons["composer.stop"] }
    var sendButton: XCUIElement { app.buttons["composer.send"] }
    var queueButton: XCUIElement { app.buttons["composer.addToQueue"] }
    var isRunning: Bool { stopButton.exists }

    /// Waits for a condition on the run loop without sleeping blindly.
    @discardableResult
    func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool { UITestSupport.waitUntil(timeout: timeout, condition) }

    func waitRunning(_ timeout: TimeInterval = 20) -> Bool { wait(timeout) { self.stopButton.exists } }

    /// Idle: no Stop button (the turn ended) and no message still waiting to be sent (the outbox sends it once the connection
    /// is back, and its turn starts then), then a moment for the reconcile with the stored history.
    func waitIdle(_ timeout: TimeInterval = 90, settle: TimeInterval = 2.5) -> Bool {
        let quiet = { !self.stopButton.exists && !self.element("chat.delivery.waiting").exists }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let ok = wait(max(1, deadline.timeIntervalSinceNow), quiet)
            pause(settle)
            if !ok || quiet() { return ok }  // a turn that began while settling is waited out too
        }
    }

    // MARK: Opening

    /// Opens a fixture chat from the list (the row's identifier carries the stored id; the label the title).
    func open(_ chat: UXChat, file: StaticString = #filePath, line: UInt = #line) {
        popToRoot("chats.list")
        if !element("chats.list").exists { openTab("chats") }
        var row = app.buttons["chat.row.\(chat.storedID)"]
        if !row.waitForExistence(timeout: 12) {
            row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS %@", chat.title)).firstMatch
        }
        if !row.exists {
            // The list has not heard of the chat yet: pull to refresh.
            scroll(up: false)
            _ = row.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(row.exists, "no list row for \(chat.title)", file: file, line: line)
        for attempt in 0..<3 {
            if !row.isHittable { _ = wait(4) { row.isHittable } }
            row.tap()
            if element("chat.transcript").waitForExistence(timeout: attempt == 0 ? 8 : 6) { break }
            note("the list row for \(chat.title) did not open on tap \(attempt + 1) (a swallowed tap)")
        }
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 12), "the chat \(chat.title) did not open", file: file, line: line)
        pause(1.2)
    }

    func newChat() {
        startNewChat()
    }

    // MARK: Typing and sending

    /// Types into the composer without sending.
    func typeDraft(_ text: String) {
        type(text, into: composerField, "the composer")
    }

    func tapPrimary() {
        for id in ["composer.send", "composer.stop"] where app.buttons[id].exists {
            app.buttons[id].tap()
            return
        }
    }

    /// A quick burst of taps on one control (`count` taps within a fraction of a second: a hurried thumb).
    func burstTap(_ element: XCUIElement, _ count: Int) {
        guard element.waitForExistence(timeout: 5) else { return XCTFail("burst target \(element) is missing") }
        element.tap(withNumberOfTaps: count, numberOfTouches: 1)
    }

    /// Types and sends, then waits until the turn is on its way (the Stop button shows) when it is expected to take a while.
    func sendAndWait(_ text: String, running: Bool = true) {
        send(text)
        if running { _ = waitRunning(15) }
    }

    /// Sends from the composer without the helper's pauses (one coordinate tap on the primary button).
    func tapSendNow() {
        let button = sendButton
        if button.waitForExistence(timeout: 5) { button.tap() }
    }

    // MARK: Gestures

    /// A back swipe from the left edge: slow drag to `fraction` of the width, hold, release (below half and no velocity the
    /// system cancels the pop; beyond it completes).
    func edgeSwipe(to fraction: CGFloat, hold: TimeInterval = 0.4) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: hold)
    }

    func goBack() {
        let back = app.buttons["BackButton"].firstMatch
        if back.exists { back.tap() } else { edgeSwipe(to: 0.8, hold: 0) }
        pause(0.8)
    }

    func goHome() {
        XCUIDevice.shared.press(.home)
        pause(1.5)
    }

    func foreground() {
        app.activate()
        pause(1.5)
    }

    // MARK: The header

    /// A picture of the navigation bar (nothing else): equal before and after something that must not touch it.
    func navBarPNG() -> Data {
        let bar = app.navigationBars.firstMatch
        return bar.exists ? bar.screenshot().pngRepresentation : Data()
    }

    // MARK: Text helpers

    /// Unique marker text for a message of this scenario run.
    func marker(_ word: String) -> String { "\(word)-\(runTag)" }

    /// The user bubbles' texts now on screen.
    var shownUserTexts: [String] { tree()?.userBubbles.map(\.text) ?? [] }

    /// The turn's end on the server (the second device waits for the gateway to report idle).
    func serverIdle(_ chat: UXChat, timeout: TimeInterval = 90) { waitServerIdle(chat, timeout: timeout) }
}

// MARK: Shared scenario shapes

extension UXCase {
    /// A fixture chat (one finished turn), the app launched signed in, the chat opened, the "before" picture taken.
    func startOnFixture(_ label: String, send: String? = "short hello", profile: String? = nil) -> UXChat {
        let chat = fixtureChat(label, send: send, profile: profile)
        start()
        open(chat)
        before()
        return chat
    }

    /// Settled: idle, the basic invariants, no duplicates, and the screen is what the server stored.
    func verifySettled(_ chat: UXChat, _ when: String, unique: [String] = [], allowQueue: Bool = false, timeout: TimeInterval = 90) {
        if !waitIdle(timeout) {
            if stopButton.exists { stopButton.tap() }
            _ = waitIdle(30)
            finding("stale", "\(when): the turn did not end within \(Int(timeout)) s of the scenario's last step (the Stop button stayed)")
        }
        checkIdle(when, allowQueue: allowQueue)
        checkChatScreen(when)
        checkNoDuplicates(when, unique: unique)
        checkMatchesServer(chat, when)
    }
}

extension UXCase {
    /// The "m:ss" of the header's "Working · m:ss" line, read from the title's text children (the spoken label leaves it out).
    func headerTimerSeconds() -> Int? {
        guard let tree = tree(), let title = tree.first("chat.title") else { return nil }
        for node in tree.descendants(of: title) where node.type == .staticText {
            if let range = node.label.range(of: #"\d+:\d\d"#, options: .regularExpression) {
                let parts = node.label[range].split(separator: ":").compactMap { Int($0) }
                if parts.count == 2 { return parts[0] * 60 + parts[1] }
            }
        }
        return nil
    }
}
// swiftlint:enable line_length
