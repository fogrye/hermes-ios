import XCTest

/// Empty and loading states (Empty.dc.html, Offline.dc.html's undo toast).
@MainActor
final class EmptyStatesAuditTests: AuditCase {
    /// First launch with a server: the shot is taken as early as the harness can, while the first answer is pending.
    func testFirstLaunchLoading() throws {
        app = XCUIApplication()
        app.launchArguments += ["-HermesResetState", "YES"]
        app.launchEnvironment["HERMES_UITEST_SERVER"] = Self.server
        app.launchEnvironment["HERMES_UITEST_TOKEN"] = Self.token
        app.launch()
        snap("chats-loading", settle: 0)
    }

    /// A filter with no matches (Waiting) gives the empty Chats state; "Chat archived · Undo" is shot and undone, so nothing
    /// reaches the server.
    func testChatsEmptyAndUndo() throws {
        expect("chats-undo-toast", "chats-empty")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        inBothOrientations {
            scrollToTop(rowPrefix: "chat.row.")
            let row = app.elements(withIdentifierPrefix: "chat.row.").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "no chat row")
            row.swipeLeft(velocity: .slow)
            pause(1)
            let archive = app.buttons["Archive"].firstMatch
            if archive.waitForExistence(timeout: 3) { archive.tap() } else { snap("chats-undo-swipe-missing") }
            if app.buttons["undo.toast.undo"].waitForExistence(timeout: 4) {
                snap("chats-undo-toast", settle: 0.4)
                tap(app.buttons["undo.toast.undo"], "Undo")
            } else {
                defect("no undo toast after archiving a chat")
            }
            pause(1)
            tap(element("chats.filter.waiting"), "the Waiting chip")
            XCTAssertTrue(element("chats.emptyNew").waitForExistence(timeout: 8), "no empty state under a filter without matches")
            snap("chats-empty", settle: 0.8)
            tap(element("chats.filter.all"), "the All chip")
            pause(0.8)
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
