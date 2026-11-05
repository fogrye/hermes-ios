import XCTest

/// Real approval / clarify requests from a live dashboard that runs with `approvals.mode: manual`.
///
/// Needs the same live dashboard as the other UI tests plus `TEST_RUNNER_HERMES_UITEST_MANUAL_APPROVALS=1` (the host
/// must really ask: `echo` is never flagged, a `chmod -R 777` is). The tests skip without it.
/// Screenshots go to `HERMES_UITEST_SCREENSHOTS` (a host directory) when set.
final class ApprovalFlowUITests: XCTestCase {
    private static let dangerousCommand = "chmod -R 777 /tmp/hermes-approve-probe-dir"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try UITestSupport.requireLiveDashboard()
        guard ProcessInfo.processInfo.environment["HERMES_UITEST_MANUAL_APPROVALS"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_HERMES_UITEST_MANUAL_APPROVALS=1 for a dashboard with approvals.mode: manual.")
        }
    }

    // MARK: Helpers

    @MainActor
    private func startChat(_ app: XCUIApplication, sending prompt: String) {
        let newChat = app.element("chats.new")
        XCTAssertTrue(newChat.waitForExistence(timeout: 20), "chat list should show the New session button")
        let composer = app.element("composer.text")
        for _ in 0..<4 where !composer.exists {
            newChat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = composer.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(composer.exists, "composer text field should appear")
        composer.tap()
        composer.typeText(prompt)
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["HERMES_UITEST_SCREENSHOTS"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }

    @MainActor
    private func waitForApprovalCard(_ app: XCUIApplication) -> XCUIElement {
        let card = app.element("chat.approval")
        XCTAssertTrue(card.waitForExistence(timeout: 120), "the server's approval request should show as a card")
        return card
    }

    @MainActor
    private func assertTurnFinished(_ app: XCUIApplication) {
        XCTAssertTrue(
            app.buttons["composer.dictate"].waitForExistence(timeout: 120), "the turn should finish and the composer go idle"
        )
    }

    @MainActor
    private func note(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.staticTexts[text].firstMatch
    }

    /// A stored session of another dashboard would be reused by `launchSignedIn`: start clean on the test server.
    @MainActor
    private func launchOnTestServer() -> XCUIApplication {
        let app = UITestSupport.launch(resetState: true)
        UITestSupport.signIn(app)
        XCTAssertTrue(app.tab("chats").waitForExistence(timeout: 30), "main UI did not appear")
        return app
    }

    /// The chat row whose accessibility label says it waits for the user.
    @MainActor
    private func markedRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS 'Needs your input'"))
    }

    @MainActor
    private func markedRow(_ app: XCUIApplication) -> XCUIElement {
        markedRows(app).firstMatch
    }

    /// The number on the Chats tab ("2 items"); 0 without a badge.
    @MainActor
    private func badgeCount(_ app: XCUIApplication) -> Int {
        "\(app.tab("chats").value ?? "")".split(separator: " ").first.flatMap { Int($0) } ?? 0
    }

    // MARK: Approval

    @MainActor
    func testApprovalCardShowsServerChoicesAndAllowOnceRunsTheCommand() throws {
        let app = launchOnTestServer()
        startChat(app, sending: "Use the terminal tool to run exactly: \(Self.dangerousCommand)")
        let card = waitForApprovalCard(app)

        for choice in ["once", "session", "always", "deny"] {
            XCTAssertTrue(app.buttons["approval.\(choice)"].exists, "the server offers \(choice)")
        }
        XCTAssertTrue(card.staticTexts[Self.dangerousCommand].exists, "the card shows the command")
        screenshot(app, "approval-card")

        app.buttons["approval.once"].tap()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists }, "answering collapses the card")
        XCTAssertTrue(note(app, "Allowed once").waitForExistence(timeout: 5), "a one-line note stays behind")
        assertTurnFinished(app)
        screenshot(app, "approval-allowed-finished")
        XCTAssertTrue(app.element("chat.tool").exists, "the command ran: its tool row is in the transcript")
    }

    @MainActor
    func testDenyCollapsesTheCardAndTheTurnFinishes() throws {
        let app = launchOnTestServer()
        startChat(app, sending: "Use the terminal tool to run exactly: \(Self.dangerousCommand)")
        let card = waitForApprovalCard(app)
        app.buttons["approval.deny"].tap()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists }, "answering collapses the card")
        XCTAssertTrue(note(app, "Denied").waitForExistence(timeout: 5))
        assertTurnFinished(app)
        screenshot(app, "approval-denied-finished")
    }

    /// A request that is open while the user is elsewhere marks the chat (row + tab badge) and the card is there when
    /// the chat is opened again (`open_requests` of the resume).
    @MainActor
    func testARequestWhileAwayMarksTheChatAndShowsWhenOpened() throws {
        let app = launchOnTestServer()
        startChat(app, sending: "Use the terminal tool to run exactly: \(Self.dangerousCommand)")
        _ = waitForApprovalCard(app)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let marked = markedRow(app)
        XCTAssertTrue(marked.waitForExistence(timeout: 20), "the chat row says it needs input")
        XCTAssertTrue(marked.label.contains("Waiting for your answer"))
        screenshot(app, "approval-list-marked")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 5) { self.badgeCount(app) == self.markedRows(app).count && self.badgeCount(app) >= 1 },
            "the Chats tab badge counts the chats that need input: \(app.tab("chats").debugDescription)"
        )
        let markedBefore = markedRows(app).count
        marked.tap()
        let card = waitForApprovalCard(app)
        screenshot(app, "approval-card-after-reopen")

        app.buttons["approval.deny"].tap()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists })
        assertTurnFinished(app)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 20) { self.markedRows(app).count == markedBefore - 1 },
            "answering clears this chat's marker"
        )
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 5) { self.badgeCount(app) == self.markedRows(app).count }, "and the badge")
        screenshot(app, "approval-list-cleared")
    }

    // MARK: Clarify

    @MainActor
    func testClarifyCardSubmitsTheChosenOption() throws {
        let app = launchOnTestServer()
        startChat(
            app,
            sending: "Use your clarify tool to ask me to choose between exactly two options: red or blue. "
                + "Then tell me in one sentence which one I chose."
        )
        let card = app.element("chat.clarify")
        XCTAssertTrue(card.waitForExistence(timeout: 120), "the clarify request should show as a card")
        screenshot(app, "clarify-card")

        let submit = app.buttons["clarify.submit"]
        XCTAssertFalse(submit.isEnabled, "Submit waits for an answer")
        let options = card.buttons.matching(NSPredicate(format: "identifier != 'clarify.submit' AND identifier != 'clarify.skip'"))
        XCTAssertGreaterThanOrEqual(options.count, 2, "the question's choices are offered")
        options.element(boundBy: 0).tap()
        XCTAssertTrue(submit.isEnabled)
        screenshot(app, "clarify-card-selected")
        submit.tap()

        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists }, "submitting collapses the card")
        XCTAssertTrue(note(app, "Answered").waitForExistence(timeout: 5))
        assertTurnFinished(app)
        screenshot(app, "clarify-answered-finished")
    }
}
