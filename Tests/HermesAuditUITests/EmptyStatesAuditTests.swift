import XCTest

/// Empty states and the undo toast (Empty.dc.html, Offline.dc.html).
@MainActor
final class EmptyStatesAuditTests: AuditCase {
    /// "Chat archived · Undo" is shot and undone, so nothing reaches the server.
    func testArchiveUndo() throws {
        expect("chats-undo-toast")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        inBothOrientations {
            scrollToTop(rowPrefix: "chat.row.")
            let row = app.elements(withIdentifierPrefix: "chat.row.").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "no chat row")
            let title = row.label
            row.swipeLeft(velocity: .slow)
            pause(1)
            tap(app.buttons["Archive"].firstMatch, "Archive", timeout: 3)
            XCTAssertTrue(app.buttons["undo.toast.undo"].waitForExistence(timeout: 4), "no undo toast after archiving a chat")
            snap("chats-undo-toast", settle: 0.4)
            tap(app.buttons["undo.toast.undo"], "Undo")
            XCTAssertTrue(
                app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch.waitForExistence(timeout: 8),
                "Undo did not bring the archived chat back"
            )
        }
    }

    /// Deletes every schedule (the server's too): run last, on its own; the next full audit seeds a fresh home.
    func testSchedulesEmpty() throws {
        expect("schedules-empty")
        launch()
        openTab("scheduled")
        XCTAssertTrue(
            element("cron.list").waitForExistence(timeout: 20) || element("cron.empty").exists, "the schedules list did not appear"
        )
        for phase in ["active", "paused", "completed"] {
            // The segment bar goes with the last job: the empty state has none.
            guard element("cron.phase.\(phase)").waitForExistence(timeout: 2) else { break }
            element("cron.phase.\(phase)").tap()
            pause(0.8)
            for _ in 0..<40 where app.elements(withIdentifierPrefix: "cron.row.").firstMatch.waitForExistence(timeout: 2) {
                app.elements(withIdentifierPrefix: "cron.row.").firstMatch.swipeLeft(velocity: .fast)
                // A swipe that stops short of deleting leaves the row's Delete button.
                tapIfPresent(app.buttons["Delete"].firstMatch, timeout: 1)
                tapIfPresent(app.alerts.buttons["Delete"].firstMatch, timeout: 1)
                pause(1.2)
            }
        }
        pause(6.5)
        XCTAssertTrue(element("cron.empty").waitForExistence(timeout: 10), "the empty schedules state did not show")
        inBothOrientations {
            snap("schedules-empty", settle: 0.8)
        }
    }
}
