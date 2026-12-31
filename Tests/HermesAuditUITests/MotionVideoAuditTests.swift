import XCTest

/// The cards that fold open and shut: the approval card's "More options" and the connection card's "Details". Each pass writes
/// wall-clock marks to `marks-<tag>.txt`, so a screen recording (`xcrun simctl io <udid> recordVideo`) can be cut around a
/// transition. The assertions are the layout facts the frames show.
final class MotionVideoAuditTests: AuditCase {
    private func mark(_ name: String) {
        let line = String(format: "%.3f %@ %@\n", Date().timeIntervalSince1970, isLandscape ? "landscape" : "portrait", name)
        let url = URL(fileURLWithPath: "\(Self.screens)/marks-\(Self.tag).txt")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Approval card fold

    /// The card's "More options" row: expands (the extra answers appear above the row, the card grows, the followed end stays
    /// in view), then collapses. Meant for a recording with slow animations: marks cut the video, the pauses are long enough
    /// for a 10x slowed spring. `scrolledUp` leaves the reader mid-history first (the card then opens in place).
    private func approvalFold(scrolledUp: Bool) throws {
        launch()
        for landscape in [false, true] {
            rotate(landscape: landscape)
            startNewChat()
            if scrolledUp {
                send("long answer please")
                waitForReply(timeout: 90)
            }
            send("approve please")
            XCTAssertTrue(element("chat.approval").waitForExistence(timeout: 60), "the approval card did not appear")
            dragKeyboardAway()
            let tag = scrolledUp ? "mid" : "end"
            let more = app.buttons["approval.more"]
            if scrolledUp { jumpToEnd() }
            XCTAssertTrue(more.waitForExistence(timeout: 10), "More options is missing")
            if scrolledUp {
                // A little up from the end (more on its side, where the viewport is short): the card stays on screen, the
                // reader is no longer following the end.
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: isLandscape ? 0.53 : 0.48))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            pause(1.0)
            snap("approval-\(tag)-collapsed")
            let collapsed = more.frame
            XCTAssertGreaterThan(more.frame.minY, app.buttons["approval.once"].frame.maxY, "the expander is under the answers")
            mark("approval-\(tag)-expand")
            more.tap()
            pause(0.3)
            snap("approval-\(tag)-expanding", settle: 0)
            pause(5)
            mark("approval-\(tag)-expanded")
            snap("approval-\(tag)-expanded", settle: 0)
            XCTAssertTrue(app.buttons["approval.session"].exists && app.buttons["approval.always"].exists, "the extra answers are missing")
            XCTAssertLessThan(app.buttons["approval.always"].frame.maxY, more.frame.minY + 1, "the extra answers are above the row")
            if !scrolledUp {
                XCTAssertTrue(more.isHittable, "the expanded card's last row is under the composer")
                XCTAssertTrue(app.buttons["approval.always"].isHittable, "an extra answer is under the composer")
            }
            XCTAssertEqual(more.label, "Fewer options")
            XCTAssertGreaterThan(more.frame.minY, collapsed.minY - 1, "the row moved up on expanding")
            // Opened in place a few points above the end, the card's last row can be under the composer: scroll to it.
            if scrolledUp {
                jumpToEnd()
                for _ in 0..<3 where !more.isHittable {
                    scroll(up: true, fast: false)
                    jumpToEnd()
                }
                XCTAssertTrue(more.isHittable, "the card's last row cannot be reached")
            }
            mark("approval-\(tag)-collapse")
            more.tap()
            pause(0.3)
            snap("approval-\(tag)-collapsing", settle: 0)
            pause(5)
            mark("approval-\(tag)-collapsed-again")
            snap("approval-\(tag)-collapsed-again", settle: 0)
            XCTAssertFalse(app.buttons["approval.session"].exists, "the extra answers stayed")
            tap(app.buttons["approval.deny"], "Deny", timeout: 5)
            waitForReply(timeout: 90)
        }
        rotate(landscape: false)
    }

    func testApprovalFoldAtTheEnd() throws { try approvalFold(scrolledUp: false) }

    func testApprovalFoldMidHistory() throws { try approvalFold(scrolledUp: true) }

    /// The connection card's "Details" row on a phone on its side.
    func testConnectionDetailsFold() throws {
        launch()
        rotate(landscape: true)
        startNewChat()
        send("mcpenable please")
        XCTAssertTrue(element("chat.connection").waitForExistence(timeout: 60), "the connection card did not appear")
        dragKeyboardAway()
        let details = app.buttons["connection.details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5), "Details is missing")
        pause(1.0)
        snap("connection-collapsed")
        mark("connection-expand")
        details.tap()
        pause(0.3)
        snap("connection-expanding", settle: 0)
        pause(5)
        mark("connection-expanded")
        snap("connection-expanded", settle: 0)
        XCTAssertEqual(details.label, "Hide details")
        details.tap()
        pause(5)
        snap("connection-collapsed-again", settle: 0)
        XCTAssertEqual(details.label, "Details")
        rotate(landscape: false)
    }
}
