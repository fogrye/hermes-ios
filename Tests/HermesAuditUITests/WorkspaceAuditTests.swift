import XCTest

/// Projects (seeded with `hermes project create`) and group chat rooms (created on the first run, kept after).
@MainActor
final class WorkspaceAuditTests: AuditCase {
    func testProjects() throws {
        expect("projects", "project-page", "project-files", "projects-add-menu")
        launch()
        XCTAssertTrue(element("chats.projects").waitForExistence(timeout: 30), "the projects button is missing")
        inBothOrientations {
            popToRoot("chats.list")
            scrollToTop()
            tap(element("chats.projects"), "the projects button")
            XCTAssertTrue(element("projects.screen").waitForExistence(timeout: 10), "the projects screen did not open")
            pause(2.0)
            snap("projects")
            tap(element("projects.add"), "the add project button")
            snap("projects-add-menu")
            tapAway()
            let row = app.elements(withIdentifierPrefix: "projects.row.").firstMatch
            tap(row, "the project row")
            XCTAssertTrue(element("project.detail").waitForExistence(timeout: 10), "the project page did not open")
            pause(2.0)
            snap("project-page")
            tap(element("project.files"), "the project files row")
            XCTAssertTrue(element("files.sheet").waitForExistence(timeout: 10), "the files sheet did not open")
            pause(2.0)
            snap("project-files")
            closeSheet()
            popToRoot("chats.list")
        }
    }

    func testRoom() throws {
        expect("room", "room-keyboard", "room-replies", "room-details")
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        ensureRoom()
        inBothOrientations {
            openRoom()
            pause(1.0)
            snap("room")
            let composer = element("room.composer")
            composer.tap()
            pause(1.2)
            composer.typeText("hello team please")
            snap("room-keyboard")
            XCTAssertTrue(app.buttons["room.send"].waitForExistence(timeout: 5), "the send button is missing")
            app.buttons["room.send"].tap()
            pause(10)
            dragKeyboardAway()
            snap("room-replies")
            tap(element("room.details"), "the room details button")
            XCTAssertTrue(element("room.details.sheet").waitForExistence(timeout: 10), "the room details did not open")
            pause(1.0)
            snap("room-details")
            closeSheet()
            popToRoot("bots.list")
        }
    }

    private func openRoom() {
        popToRoot("bots.list")
        let row = app.elements(withIdentifierPrefix: "room.row.").firstMatch
        tap(row, "the room row")
        XCTAssertTrue(element("room.composer").waitForExistence(timeout: 12), "the room did not open")
    }

    /// Creates "Audit room" with two agents when the Bots tab has no room yet.
    private func ensureRoom() {
        if app.elements(withIdentifierPrefix: "room.row.").firstMatch.waitForExistence(timeout: 4) { return }
        tap(element("bots.new"), "the new button")
        tap(element("bots.new.room"), "the new group chat item", timeout: 5)
        XCTAssertTrue(element("newRoom.sheet").waitForExistence(timeout: 10), "the new group chat sheet did not open")
        type("Audit room", into: element("newRoom.name"), "the room name field")
        dismissKeyboardWithReturnKey()
        let members = app.elements(withIdentifierPrefix: "newRoom.bot.").allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(members.count, 2, "fewer than two agents to put in the room")
        for member in members.prefix(2) { member.tap() }
        pause(0.8)
        tap(element("newRoom.create"), "the Create button")
        XCTAssertTrue(element("room.composer").waitForExistence(timeout: 15), "the new room did not open")
        popToRoot("bots.list")
    }

    /// The keyboard goes by its Return key: a drag from the sheet's top down would dismiss the sheet itself.
    private func dismissKeyboardWithReturnKey() {
        guard app.keyboards.firstMatch.exists else { return }
        let key = app.keyboards.buttons.matching(
            NSPredicate(format: "label IN[c] {'return', 'done', 'go', 'next'}")
        ).firstMatch
        if key.exists { key.tap() }
        pause(0.6)
    }
}
