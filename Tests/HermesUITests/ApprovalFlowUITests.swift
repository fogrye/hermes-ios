import XCTest

/// Real approval / clarify requests from the throwaway mutation dashboard, which must run with `approvals.mode: manual`.
///
/// Needs `HERMES_UITEST_MUTATE_URL` plus `TEST_RUNNER_HERMES_UITEST_MANUAL_APPROVALS=1` (the host must really ask:
/// `echo` is never flagged, a `chmod -R 777` is, and Allow once actually runs it on that host). The tests skip without them.
@MainActor
class ApprovalFlowUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }
    override nonisolated class var needsManualApprovals: Bool { true }
    override nonisolated class var screenPrefix: String { "approval-ui" }

    private static let dangerousCommand = "chmod -R 777 /tmp/hermes-approve-probe-dir"

    // MARK: Helpers

    private func waitForApprovalCard(_ app: XCUIApplication) -> XCUIElement {
        let card = app.element("chat.approval")
        XCTAssertTrue(card.waitForExistence(timeout: 120), "the server's approval request should show as a card")
        return card
    }

    private func assertTurnFinished(_ app: XCUIApplication) {
        XCTAssertTrue(
            app.buttons["composer.dictate"].waitForExistence(timeout: 120), "the turn should finish and the composer go idle"
        )
    }

    private func note(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.staticTexts[text].firstMatch
    }

    /// The chat row whose accessibility label says it waits for the user.
    private func markedRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS 'Needs your input'"))
    }

    private func markedRow(_ app: XCUIApplication) -> XCUIElement {
        markedRows(app).firstMatch
    }

    /// iOS 26's accessibility tree has no element for a tab's badge; iOS 27 reports it as the tab's value.
    private var exposesTabBadge: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    /// The number on the Chats tab ("2 items"); 0 without a badge.
    private func badgeCount(_ app: XCUIApplication) -> Int {
        "\(app.tab("chats").value ?? "")".split(separator: " ").first.flatMap { Int($0) } ?? 0
    }

    // MARK: Approval

    func testApprovalCardShowsServerChoicesAndAllowOnceRunsTheCommand() throws {
        let app = try launchOnTestServer()
        startChat(sending: "Use the terminal tool to run exactly: \(Self.dangerousCommand)")
        let card = waitForApprovalCard(app)

        for choice in ["once", "deny", "more"] {
            XCTAssertTrue(app.buttons["approval.\(choice)"].exists, "the card shows \(choice)")
        }
        let more = app.buttons["approval.more"]
        XCTAssertFalse(app.buttons["approval.session"].exists, "collapsed by default")
        XCTAssertEqual(more.label, "More options")
        // The disclosure row is the last row of the card: below Deny / Allow Once, across the card.
        XCTAssertGreaterThan(more.frame.minY, app.buttons["approval.once"].frame.maxY, "the expander sits under the answers")
        XCTAssertGreaterThan(more.frame.width, card.frame.width * 0.8, "the expander is a full-width row")
        XCTAssertLessThanOrEqual(more.frame.maxY, card.frame.maxY + 1, "the expander is inside the card, at its bottom")
        more.tap()
        for choice in ["session", "always"] {
            XCTAssertTrue(app.buttons["approval.\(choice)"].waitForExistence(timeout: 3), "More options offers \(choice)")
        }
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 3) { more.label == "Fewer options" }, "the row reads Fewer options")
        // The extra answers sit between the primary row and the expander, which moved down with the growth.
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 3) {
                let session = app.buttons["approval.session"].frame, always = app.buttons["approval.always"].frame
                return session.minY > app.buttons["approval.once"].frame.maxY - 1 && always.maxY < more.frame.minY + 1
            },
            "the extra answers sit between Allow Once and the expander"
        )
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 3) { app.buttons["approval.always"].isHittable && more.isHittable },
            "the grown card is fully in view above the composer"
        )
        more.tap()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 3) { !app.buttons["approval.session"].exists }, "the card collapsed")
        XCTAssertEqual(more.label, "More options")
        XCTAssertTrue(card.staticTexts[Self.dangerousCommand].exists, "the card shows the command")
        shot("approval-card")

        app.buttons["approval.once"].tap()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists }, "answering collapses the card")
        XCTAssertTrue(note(app, "Allowed once").waitForExistence(timeout: 5), "a one-line note stays behind")
        assertTurnFinished(app)
        shot("approval-allowed-finished")
        XCTAssertTrue(app.element("chat.tool").exists, "the command ran: its tool row is in the transcript")
    }

    func testDenyCollapsesTheCardAndTheTurnFinishes() throws {
        let app = try launchOnTestServer()
        startChat(sending: "Use the terminal tool to run exactly: \(Self.dangerousCommand)")
        let card = waitForApprovalCard(app)
        app.buttons["approval.deny"].tap()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists }, "answering collapses the card")
        XCTAssertTrue(note(app, "Denied").waitForExistence(timeout: 5))
        assertTurnFinished(app)
        shot("approval-denied-finished")
    }

    /// A request that is open while the user is elsewhere marks the chat (row + tab badge) and the card is there when
    /// the chat is opened again (`open_requests` of the resume).
    func testARequestWhileAwayMarksTheChatAndShowsWhenOpened() throws {
        let app = try launchOnTestServer()
        startChat(sending: "Use the terminal tool to run exactly: \(Self.dangerousCommand)")
        _ = waitForApprovalCard(app)

        goBack()
        let marked = markedRow(app)
        XCTAssertTrue(marked.waitForExistence(timeout: 20), "the chat row says it needs input")
        XCTAssertTrue(marked.label.contains("Waiting for your answer"))
        shot("approval-list-marked")
        if exposesTabBadge {
            XCTAssertTrue(
                UITestSupport.waitUntil(timeout: 5) { self.badgeCount(app) == self.markedRows(app).count && self.badgeCount(app) >= 1 },
                "the Chats tab badge counts the chats that need input: \(app.tab("chats").debugDescription)"
            )
        }
        let markedBefore = markedRows(app).count
        marked.tap()
        let card = waitForApprovalCard(app)
        shot("approval-card-after-reopen")

        app.buttons["approval.deny"].tap()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists })
        assertTurnFinished(app)

        goBack()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 20) { self.markedRows(app).count == markedBefore - 1 },
            "answering clears this chat's marker"
        )
        if exposesTabBadge {
            XCTAssertTrue(UITestSupport.waitUntil(timeout: 5) { self.badgeCount(app) == self.markedRows(app).count }, "and the badge")
        }
        shot("approval-list-cleared")
    }

    // MARK: Clarify

    func testClarifyCardSubmitsTheChosenOption() throws {
        let app = try launchOnTestServer()
        startChat(
            sending: "Use your clarify tool to ask me to choose between exactly two options: red or blue. "
                + "Then tell me in one sentence which one I chose."
        )
        let card = app.element("chat.clarify")
        XCTAssertTrue(card.waitForExistence(timeout: 120), "the clarify request should show as a card")
        shot("clarify-card")

        let submit = app.buttons["clarify.submit"]
        XCTAssertFalse(submit.isEnabled, "Submit waits for an answer")
        let options = card.buttons.matching(NSPredicate(format: "identifier != 'clarify.submit' AND identifier != 'clarify.skip'"))
        XCTAssertGreaterThanOrEqual(options.count, 2, "the question's choices are offered")
        options.element(boundBy: 0).tap()
        XCTAssertTrue(submit.isEnabled)
        shot("clarify-card-selected")
        submit.tap()

        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { !card.exists }, "submitting collapses the card")
        XCTAssertTrue(note(app, "Answered").waitForExistence(timeout: 5))
        assertTurnFinished(app)
        shot("clarify-answered-finished")
    }
}
