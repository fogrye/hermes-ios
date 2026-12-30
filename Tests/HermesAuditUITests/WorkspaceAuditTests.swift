import XCTest

/// Projects (seeded with `hermes project create`) and group chat rooms (created on the first run, kept after).
@MainActor
final class WorkspaceAuditTests: AuditCase {
    func testProjects() throws {
        expect("projects", "project-page", "project-files", "projects-add-menu")
        launch()
        XCTAssertTrue(projectsButton.waitForExistence(timeout: 30), "the projects button is missing")
        inBothOrientations {
            popToRoot("chats.list")
            scrollToTop()
            openProjectsScreen()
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
        expect("room", "room-mention", "room-keyboard", "room-replies", "room-details")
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
            composer.typeText("@")
            pause(0.8)
            snap("room-mention")
            composer.typeText(XCUIKeyboardKey.delete.rawValue)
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
            chooseLead()
            snap("room-details")
            closeSheet()
            popToRoot("bots.list")
        }
    }

    /// The member rows of the room details show who the lead is once "Who answers" is "The lead" and a lead is chosen.
    private func chooseLead() {
        let first = app.elements(withIdentifierPrefix: "room.member.").firstMatch
        guard first.waitForExistence(timeout: 5) else { return defect("the room details list no member") }
        let title = first.label.components(separatedBy: ",").first ?? first.label
        tap(app.buttons["room.details.routing"].firstMatch, "the Who answers menu")
        tap(app.buttons["The lead"].firstMatch, "the The lead item", timeout: 5)
        tap(app.buttons["room.details.lead"].firstMatch, "the Lead menu")
        tap(app.buttons[title].firstMatch, "the lead's item", timeout: 5)
        pause(0.8)
    }

    /// The room details while the members work: a message was just sent, so the rows show Working and Waiting.
    func testRoomDetailsLive() throws {
        expect("room-details-live")
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        ensureRoom()
        inBothOrientations {
            openRoom()
            let composer = element("room.composer")
            composer.tap()
            pause(1.0)
            composer.typeText("hello team please")
            XCTAssertTrue(app.buttons["room.send"].waitForExistence(timeout: 5), "the send button is missing")
            app.buttons["room.send"].tap()
            // On its side the bar with the button is gone while the keyboard is up.
            dragKeyboardAway()
            tap(element("room.details"), "the room details button", timeout: 30)
            XCTAssertTrue(element("room.details.sheet").waitForExistence(timeout: 10), "the room details did not open")
            snap("room-details-live", settle: 0.2)
            closeSheet()
            pause(10)
            popToRoot("bots.list")
        }
    }

    /// Launches, makes a room of the first four bots and returns their handles and a send helper.
    private func makeStatusRoom(_ name: String) -> (handles: [String], send: (String) -> Void) {
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        tap(element("bots.new.room"), "the new group chat button")
        XCTAssertTrue(element("newRoom.sheet").waitForExistence(timeout: 10), "the new group chat sheet did not open")
        type(name, into: element("newRoom.name"), "the room name field")
        dismissKeyboardWithReturnKey()
        let bots = app.elements(withIdentifierPrefix: "newRoom.bot.").allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(bots.count, 4, "fewer than four agents for the room")
        let handles = bots.prefix(4).map { $0.identifier.replacingOccurrences(of: "newRoom.bot.", with: "").lowercased() }
        for bot in bots.prefix(4) { bot.tap() }
        pause(0.8)
        tap(element("newRoom.create"), "the Create button")
        XCTAssertTrue(element("room.composer").waitForExistence(timeout: 15), "the new room did not open")
        let send = { [self] (text: String) in
            let composer = element("room.composer")
            composer.tap()
            pause(0.8)
            composer.typeText(text)
            tap(app.buttons["room.send"], "the send button", timeout: 5)
        }
        return (handles, send)
    }

    /// Room details while one member works and another waits behind it (the room runs one turn at a time).
    func testRoomDetailsStatuses() throws {
        expect("room-details-statuses")
        let (handles, send) = makeStatusRoom("Status room")
        send("@\(handles[0]) slow reply please")
        pause(2)
        send("@\(handles[2]) slow reply please")
        pause(25)
        dragKeyboardAway()
        inBothOrientations {
            tap(element("room.details"), "the room details button", timeout: 5)
            XCTAssertTrue(element("room.details.sheet").waitForExistence(timeout: 10), "the room details did not open")
            pause(0.6)
            snap("room-details-statuses", settle: 0.2)
            closeSheet()
        }
    }

    /// Room details after a member's turn failed (the mock provider answers "boom" with an error).
    func testRoomDetailsFailed() throws {
        expect("room-details-failed")
        let (handles, send) = makeStatusRoom("Failed room")
        send("@\(handles[3]) boom")
        pause(110)
        dragKeyboardAway()
        snap("room-failed-chat", settle: 0.2)
        inBothOrientations {
            tap(element("room.details"), "the room details button", timeout: 5)
            XCTAssertTrue(element("room.details.sheet").waitForExistence(timeout: 10), "the room details did not open")
            pause(0.6)
            snap("room-details-failed", settle: 0.2)
            closeSheet()
        }
    }

    /// New Group Chat with two bots picked.
    func testNewRoomSheet() throws {
        expect("new-room")
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        inBothOrientations {
            popToRoot("bots.list")
            scrollToTop(rowPrefix: "bot.row.")
            tap(element("bots.new.room"), "the new group chat button")
            XCTAssertTrue(element("newRoom.sheet").waitForExistence(timeout: 10), "the new group chat sheet did not open")
            let bots = app.elements(withIdentifierPrefix: "newRoom.bot.").allElementsBoundByIndex
            XCTAssertGreaterThanOrEqual(bots.count, 2, "fewer than two bots to pick")
            for bot in bots.prefix(2) { bot.tap() }
            pause(0.8)
            snap("new-room")
            closeSheet()
        }
    }

    /// Repositories: the sheet as it opens, and after Scan Host.
    func testRepos() throws {
        expect("repos", "repos-scanned")
        launch()
        XCTAssertTrue(projectsButton.waitForExistence(timeout: 30), "the projects button is missing")
        inBothOrientations {
            popToRoot("chats.list")
            scrollToTop()
            openProjectsScreen()
            XCTAssertTrue(element("projects.screen").waitForExistence(timeout: 10), "the projects screen did not open")
            tap(element("projects.add"), "the add project button")
            tap(app.buttons["projects.find"].firstMatch, "the Find Repositories item")
            XCTAssertTrue(element("projects.finder").waitForExistence(timeout: 10), "the repositories sheet did not open")
            pause(2.0)
            snap("repos")
            tap(app.buttons["projects.scan"].firstMatch, "the Scan Host button")
            _ = UITestSupport.waitUntil(timeout: 60) { !self.app.staticTexts["Looking for repositories…"].exists }
            pause(1.0)
            snap("repos-scanned")
            closeSheet()
            popToRoot("chats.list")
        }
    }

    /// New Worktree, from the git project's page (the seed's project folder is a git repository).
    func testWorktree() throws {
        expect("worktree")
        launch()
        XCTAssertTrue(projectsButton.waitForExistence(timeout: 30), "the projects button is missing")
        inBothOrientations {
            openAuditProject()
            let add = element("project.worktree.new")
            for _ in 0..<8 where !(add.exists && add.isHittable) { scroll(up: true) }
            tap(add, "the New Worktree row")
            XCTAssertTrue(element("worktree.sheet").waitForExistence(timeout: 10), "the new worktree sheet did not open")
            pause(1.5)
            snap("worktree")
            closeSheet()
            popToRoot("chats.list")
        }
    }

    /// The workspace sheet of a chat that runs in the git project.
    func testWorkspaceSheet() throws {
        expect("workspace")
        launch()
        XCTAssertTrue(projectsButton.waitForExistence(timeout: 30), "the projects button is missing")
        openAuditProject()
        tap(element("project.newChat"), "the project's New Chat row")
        XCTAssertTrue(element("composer.text").waitForExistence(timeout: 10), "the composer did not appear")
        send("short hello")
        waitForReply()
        inBothOrientations {
            tap(element("chat.workspace"), "the workspace pill")
            XCTAssertTrue(element("workspace.sheet").waitForExistence(timeout: 10), "the workspace sheet did not open")
            pause(1.5)
            snap("workspace")
            closeSheet()
        }
        popToRoot("chats.list")
    }

    /// Rename session, from a chat row's long-press menu.
    func testRenameSheet() throws {
        expect("rename")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list is missing")
        inBothOrientations {
            popToRoot("chats.list")
            scrollToTop(rowPrefix: "chat.row.")
            let row = app.elements(withIdentifierPrefix: "chat.row.").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "no chat row")
            row.press(forDuration: 1.2)
            tap(app.buttons["Rename…"].firstMatch, "the Rename item", timeout: 5)
            XCTAssertTrue(element("rename.field").waitForExistence(timeout: 10), "the rename sheet did not open")
            pause(1.0)
            snap("rename")
            closeSheet()
        }
    }

    private func openAuditProject() {
        popToRoot("chats.list")
        scrollToTop()
        openProjectsScreen()
        XCTAssertTrue(element("projects.screen").waitForExistence(timeout: 10), "the projects screen did not open")
        pause(1.5)
        tap(app.elements(withIdentifierPrefix: "projects.row.").firstMatch, "the project row")
        XCTAssertTrue(element("project.detail").waitForExistence(timeout: 10), "the project page did not open")
        pause(1.5)
    }

    private func openRoom() {
        popToRoot("bots.list")
        scrollToEnd(rowPrefix: "room.row.")
        let row = app.elements(withIdentifierPrefix: "room.row.").firstMatch
        tap(row, "the room row")
        XCTAssertTrue(element("room.composer").waitForExistence(timeout: 12), "the room did not open")
    }

    /// Creates "Audit room" with two agents when the Bots tab has no room yet.
    private func ensureRoom() {
        scrollToEnd(rowPrefix: "room.row.")
        let exists = app.elements(withIdentifierPrefix: "room.row.").firstMatch.waitForExistence(timeout: 4)
        scrollToTop(rowPrefix: "bot.row.")
        if exists { return }
        tap(element("bots.new.room"), "the new group chat button")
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
        // A coordinate tap: the key's accessibility frame is partly under the sheet's bottom edge (scroll-to-visible fails).
        if key.exists { key.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        pause(0.6)
    }
}
