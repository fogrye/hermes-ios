import XCTest

/// Login, the three list tabs (top and end of each), the schedule pages and the empty new chat.
@MainActor
final class ListsAuditTests: AuditCase {
    func testLogin() throws {
        expect("login", "login-keyboard")
        launch(signedIn: false)
        XCTAssertTrue(element("login.username").waitForExistence(timeout: 30), "the password form did not appear")
        inBothOrientations {
            pause(0.8)
            snap("login")
            let username = app.textFields["login.username"]
            username.tap()
            pause(1.2)
            snap("login-keyboard")
            dragKeyboardAway()
            if app.keyboards.firstMatch.exists { tapAway() }
        }
    }

    func testChatsList() throws {
        expect(
            "chats-list", "chats-pinned", "chats-list-end", "chats-search", "chats-search-results", "chats-search-empty",
            "chats-view-options"
        )
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        // The search is the last step of a pass and the app is launched again for the other orientation: the system's "close" X
        // of the search bar does not end the search through XCUITest, and a search left open hides the folder button.
        func pass() {
            scrollToTop(rowPrefix: "chat.row.")
            snap("chats-list")
            // A slow drag leaves a date header pinned under the bar with rows passing under it.
            scroll(up: true, fast: false)
            snap("chats-pinned")
            scrollToEnd(rowPrefix: "chat.row.")
            snap("chats-list-end")
            checkClearsTabBar(rowPrefix: "chat.row.", "Chats list end")
            scrollToTop(rowPrefix: "chat.row.")
            // The folder button toggles the grouping; its long-press menu holds "Projects…" and Group By.
            let folder = projectsButton
            XCTAssertTrue(folder.waitForExistence(timeout: 10), "the folder button is missing")
            folder.press(forDuration: 1.0)
            pause(0.8)
            snap("chats-view-options")
            tapAway()
            let search = app.revealChatSearch()
            search.tap()
            pause(1)
            snap("chats-search")
            search.typeText("aud")
            pause(2)
            snap("chats-search-results")
            search.typeText("zzzz-nothing")
            pause(1.5)
            snap("chats-search-empty")
        }
        rotate(landscape: false)
        pass()
        app.terminate()
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        rotate(landscape: true)
        pass()
        rotate(landscape: false)
    }

    /// Search opens, filters, and the field's close circle ends it: the folder button is back and the field is gone.
    func testChatsSearchClose() throws {
        expect("chats-search-idle", "chats-search-open", "chats-search-typed", "chats-search-nokb", "chats-search-closed")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        func pass() {
            snap("chats-search-idle")
            let search = app.revealChatSearch()
            search.tap()
            pause(1)
            snap("chats-search-open")
            search.typeText("aud")
            pause(2)
            snap("chats-search-typed")
            // The Search key puts the keyboard away; the field stays on top and the tab bar stays hidden.
            tap(app.keyboards.buttons["Search"], "the keyboard's Search key", timeout: 3)
            element("chats.list").swipeUp()
            pause(1)
            snap("chats-search-nokb")
            app.buttons["chats.searchClose"].tap()
            pause(1)
            pause(1)
            snap("chats-search-closed")
            XCTAssertTrue(projectsButton.waitForExistence(timeout: 5), "the folder button did not come back")
            XCTAssertFalse(app.textFields["Search sessions"].exists, "the search field is still open")
        }
        rotate(landscape: false)
        pass()
        rotate(landscape: true)
        pass()
        rotate(landscape: false)
    }

    /// Close with the keyboard still up (the frame-by-frame video check of the cut back to the idle list).
    func testChatsSearchCloseKeyboardUp() throws {
        expect("chats-search-kbclosed")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        func pass() {
            let search = app.revealChatSearch()
            search.tap()
            pause(1)
            search.typeText("aud")
            pause(2)
            app.buttons["chats.searchClose"].tap()
            pause(1)
            snap("chats-search-kbclosed")
            pause(1)
        }
        rotate(landscape: false)
        pass()
        rotate(landscape: true)
        pass()
        rotate(landscape: false)
    }

    /// The row's swipe actions (leading Pin / Unread, trailing Delete / Archive) and its long-press menu, and the Run In
    /// sheet ("New Chat in…" from the new-chat button's menu).
    func testRowActionsAndRunIn() throws {
        expect("row-swipe-leading", "row-swipe-trailing", "row-menu", "run-in", "chats-by-project")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        inBothOrientations {
            scrollToTop(rowPrefix: "chat.row.")
            let row = app.elements(withIdentifierPrefix: "chat.row.").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "no chat row")
            row.swipeRight(velocity: .slow)
            pause(0.8)
            snap("row-swipe-leading")
            row.swipeLeft(velocity: .slow)
            pause(0.4)
            row.swipeLeft(velocity: .slow)
            pause(0.8)
            snap("row-swipe-trailing")
            row.swipeRight(velocity: .slow)
            pause(0.8)
            row.press(forDuration: 1.2)
            pause(1)
            snap("row-menu")
            tapAway()
            // A tap starts a chat; the menu with "New Chat in…" is a long press.
            XCTAssertTrue(element("chats.new").waitForExistence(timeout: 10), "the new chat button is missing")
            let runIn = app.buttons["New Chat in…"].firstMatch
            // An agent's item, by its label: the menu does not expose the items' identifiers.
            let agent = app.buttons["cipher"].firstMatch
            // The press is swallowed while the row's menu is still closing. Never again once the menu is open: it covers the
            // button, and the press would pick an agent.
            for _ in 0..<3 where !agent.exists {
                element("chats.new").press(forDuration: 1.0)
                _ = agent.waitForExistence(timeout: 5)
            }
            // On its side the menu opens upwards, the agents fill it and "New Chat in…" is above its top edge. The menu is
            // scrolled by a slow drag held still at its end: a fast swipe on an item was taken as a tap that opened a chat.
            // Not `isHittable`: it fails the test outright for an item scrolled out of the menu.
            for _ in 0..<3 where !(runIn.exists && app.windows.firstMatch.frame.contains(runIn.frame)) {
                let from = agent.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                from.press(
                    forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 120)),
                    withVelocity: .slow, thenHoldForDuration: 0.3
                )
                pause(0.8)
            }
            tap(runIn, "New Chat in…")
            XCTAssertTrue(element("workspace.picker").waitForExistence(timeout: 10), "the Run In sheet did not open")
            pause(1.5)
            snap("run-in")
            closeSheet()
            // The view-options menu's Group By picker items carry no identifier of their own: they are buttons by label.
            scrollToTop(rowPrefix: "chat.row.")
            // The folder button is the grouping toggle: a tap groups by project, the next one by date again.
            tap(projectsButton, "the folder toggle")
            pause(2)
            snap("chats-by-project")
            tap(projectsButton, "the folder toggle")
        }
    }

    /// A project chip ("infra/") filters the list to that project's chats.
    func testChatsProjectChip() throws {
        expect("chats-project-chip")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        inBothOrientations {
            scrollToTop(rowPrefix: "chat.row.")
            let chip = app.elements(withIdentifierPrefix: "chats.filter.project.").firstMatch
            tap(chip, "the first project chip")
            pause(1)
            snap("chats-project-chip")
            tap(element("chats.filter.all"), "the All chip")
        }
    }

    /// A pushed chat's back button reads "Chats", and the list's title is back when it pops.
    func testChatsPushPop() throws {
        expect("chats-pushed", "chats-popped")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        inBothOrientations {
            scrollToTop(rowPrefix: "chat.row.")
            tap(app.elements(withIdentifierPrefix: "chat.row.").firstMatch, "the first chat row")
            pause(2)
            snap("chats-pushed")
            popToRoot("chats.list")
            pause(1)
            snap("chats-popped")
        }
    }

    func testBots() throws {
        expect("bots", "bots-end", "bots-new-menu")
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        pinBots("atlas", "beacon")
        inBothOrientations {
            scrollToTop(rowPrefix: "bot.row.")
            snap("bots")
            scrollToEnd(rowPrefix: "bot.row.")
            snap("bots-end")
            checkClearsTabBar(rowPrefix: "bot.row.", "Bots list end")
            scrollToTop(rowPrefix: "bot.row.")
            XCTAssertTrue(element("bots.new").waitForExistence(timeout: 5), "the new button is missing")
            element("bots.new").press(forDuration: 1.0)
            pause(0.8)
            snap("bots-new-menu")
            tapAway()
        }
    }

    /// Pins the agents through their context menu so the pinned grid exists (a row already pinned offers "Unpin": left alone).
    private func pinBots(_ names: String...) {
        for name in names {
            let row = element("bot.row.\(name)")
            guard row.waitForExistence(timeout: 5) else { continue }
            row.press(forDuration: 1.2)
            let pin = app.buttons["Pin"]
            if pin.waitForExistence(timeout: 3) { pin.tap() } else { tapAway() }
            pause(1.5)
        }
    }

    func testSchedules() throws {
        expect("schedules", "schedules-end", "schedule-detail", "schedule-editor", "schedule-editor-keyboard")
        launch()
        openTab("scheduled")
        XCTAssertTrue(element("cron.list").waitForExistence(timeout: 20), "the schedules list did not appear")
        pause(1.5)
        inBothOrientations {
            scrollToTop(rowPrefix: "cron.row.")
            snap("schedules")
            scrollToEnd(rowPrefix: "cron.row.")
            snap("schedules-end")
            checkClearsTabBar(rowPrefix: "cron.row.", "Schedules list end")
            scrollToTop(rowPrefix: "cron.row.")
            tap(element("cron.new"), "the new schedule button")
            XCTAssertTrue(element("cron.editor").waitForExistence(timeout: 8), "the schedule editor did not open")
            snap("schedule-editor")
            tap(element("cron.editor.name"), "the schedule editor's name field")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard did not come up for the name")
            snap("schedule-editor-keyboard")
            closeSheet()
        }
        let daily = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cron.row.' AND label CONTAINS 'daily summary'"))
        inBothOrientations {
            scrollToTop()
            tap(daily.firstMatch, "the daily summary row")
            XCTAssertTrue(element("cron.detail").waitForExistence(timeout: 10), "the schedule page did not open")
            snap("schedule-detail")
            popToRoot("cron.list")
        }
    }

    /// A schedule whose run fails (the mock provider errors on "boom"): the Failed tile, the error and the failed history row.
    func testScheduleFailedRun() throws {
        expect("schedule-detail-failed", "schedule-detail-failed-end")
        launch()
        openTab("scheduled")
        XCTAssertTrue(element("cron.list").waitForExistence(timeout: 20), "the schedules list did not appear")
        tap(element("cron.new"), "the new schedule button")
        XCTAssertTrue(element("cron.editor").waitForExistence(timeout: 8), "the schedule editor did not open")
        type("Backup verification", into: element("cron.editor.name"), "the name field")
        tap(element("cron.editor.prompt"), "the prompt field")
        element("cron.editor.prompt").typeText("boom: restore last night's snapshot into a scratch volume and compare checksums.")
        scroll(up: false, fast: false, in: element("cron.editor"))
        pause(0.8)
        tap(element("cron.editor.save"), "Create")
        pause(2)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cron.row.' AND label CONTAINS 'Backup verification'"))
        tap(row.firstMatch, "the Backup verification row")
        XCTAssertTrue(element("cron.detail").waitForExistence(timeout: 10), "the schedule page did not open")
        tap(element("cron.detail.runNow"), "Run Now")
        XCTAssertTrue(element("cron.detail.error").waitForExistence(timeout: 180), "the run never failed")
        pause(2)
        inBothOrientations {
            scrollToTop()
            snap("schedule-detail-failed")
            scrollToEnd()
            snap("schedule-detail-failed-end")
        }
    }

    /// A schedule whose run is stopped with Cancel Run (the mock holds a turn on "hold"): the Last run tile and the history row.
    func testScheduleCancelledRun() throws {
        expect("schedule-detail-cancelled", "schedule-detail-cancelled-end")
        launch()
        openTab("scheduled")
        XCTAssertTrue(element("cron.list").waitForExistence(timeout: 20), "the schedules list did not appear")
        tap(element("cron.new"), "the new schedule button")
        XCTAssertTrue(element("cron.editor").waitForExistence(timeout: 8), "the schedule editor did not open")
        type("Nightly index rebuild", into: element("cron.editor.name"), "the name field")
        tap(element("cron.editor.prompt"), "the prompt field")
        element("cron.editor.prompt").typeText("hold the line while the index rebuilds.")
        scroll(up: false, fast: false, in: element("cron.editor"))
        pause(0.8)
        tap(element("cron.editor.save"), "Create")
        pause(2)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cron.row.' AND label CONTAINS 'Nightly index rebuild'"))
        tap(row.firstMatch, "the Nightly index rebuild row")
        XCTAssertTrue(element("cron.detail").waitForExistence(timeout: 10), "the schedule page did not open")
        tap(element("cron.detail.runNow"), "Run Now")
        scrollToEnd()
        XCTAssertTrue(element("cron.detail.cancel").waitForExistence(timeout: 120), "the run never showed Cancel Run")
        pause(3)
        tap(element("cron.detail.cancel"), "Cancel Run")
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("cron.detail.cancel"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 90), .completed, "Cancel Run stayed")
        pause(4)
        inBothOrientations {
            scrollToTop()
            snap("schedule-detail-cancelled")
            scrollToEnd()
            snap("schedule-detail-cancelled-end")
        }
    }

    /// The sign-in form with the keyboard away, and with the session token entry open.
    func testLoginForm() throws {
        expect("login-form", "login-token")
        launch(signedIn: false)
        XCTAssertTrue(element("login.username").waitForExistence(timeout: 30), "the password form did not appear")
        inBothOrientations {
            pause(0.8)
            dragKeyboardAway()
            if app.keyboards.firstMatch.exists { tapAway() }
            pause(0.5)
            snap("login-form")
            tap(element("login.tokenToggle"), "the token link", timeout: 5)
            XCTAssertTrue(element("login.token").waitForExistence(timeout: 5), "the session token field did not open")
            pause(0.8)
            snap("login-token")
            tap(element("login.tokenToggle"), "the token link")
        }
    }

    /// Creates a weekday and a weekly job through the editor (so the list has Today / This week groups), then the tabs.
    func testSchedulesFilled() throws {
        expect("schedules-filled", "schedules-paused", "schedules-completed")
        launch()
        openTab("scheduled")
        XCTAssertTrue(element("cron.list").waitForExistence(timeout: 20), "the schedules list did not appear")
        for (name, frequency) in [("Inbox triage", "weekdays"), ("Weekly dependency audit", "weekly")] {
            tap(element("cron.new"), "the new schedule button")
            XCTAssertTrue(element("cron.editor").waitForExistence(timeout: 8), "the schedule editor did not open")
            type(name, into: element("cron.editor.name"), "the name field")
            tap(element("cron.editor.prompt"), "the prompt field")
            element("cron.editor.prompt").typeText("Summarize what changed and tell me only if something needs me.")
            // A downward drag inside the form dismisses the keyboard (a drag from the window edge would close the sheet).
            scroll(up: false, fast: false, in: element("cron.editor"))
            pause(0.8)
            tap(element("cron.editor.frequency.\(frequency)"), "the \(frequency) segment")
            pause(0.6)
            if frequency == "weekdays" { snap("schedule-editor-weekdays") }
            tap(element("cron.editor.save"), "Create")
            pause(2)
        }
        inBothOrientations {
            scrollToTop(rowPrefix: "cron.row.")
            snap("schedules-filled")
            tap(element("cron.phase.paused"), "the Paused segment")
            pause(0.8)
            snap("schedules-paused")
            tap(element("cron.phase.completed"), "the Completed segment")
            pause(0.8)
            snap("schedules-completed")
            tap(element("cron.phase.active"), "the Active segment")
        }
    }

    /// The paused and completed states: a paused row with its swipe, the paused page, and a one-shot job ("Renew homelab.dev domain": a one-shot job that is `completed` in the audit home; a one-shot only completes when its
    /// time passes inside a running scheduler, a manual run leaves it scheduled) and its page. Needs that job.
    func testSchedulesStates() throws {
        expect(
            "schedule-detail-active", "schedules-paused-swipe", "schedule-detail-paused",
            "schedule-detail-completed", "schedule-detail-completed-end"
        )
        launch()
        openTab("scheduled")
        XCTAssertTrue(element("cron.list").waitForExistence(timeout: 20), "the schedules list did not appear")
        let active = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cron.row.' AND label CONTAINS 'daily summary'"))
        tap(active.firstMatch, "the daily summary row")
        XCTAssertTrue(element("cron.detail").waitForExistence(timeout: 10), "the schedule page did not open")
        inBothOrientations {
            pause(0.8)
            scrollToEnd()
            snap("schedule-detail-active")
            scrollToTop()
        }
        popToRoot("cron.list")
        let oneShot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cron.row.' AND label CONTAINS 'Renew homelab'"))
        if !oneShot.firstMatch.waitForExistence(timeout: 3) { tap(element("cron.phase.completed"), "the Completed segment") }
        tap(oneShot.firstMatch, "the one-shot job")
        XCTAssertTrue(element("cron.detail").waitForExistence(timeout: 10), "the schedule page did not open")
        inBothOrientations {
            pause(0.8)
            snap("schedule-detail-completed")
            scrollToEnd()
            snap("schedule-detail-completed-end")
            scrollToTop()
        }
        popToRoot("cron.list")
        tap(element("cron.phase.paused"), "the Paused segment")
        pause(0.8)
        let paused = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cron.row.'")).firstMatch
        XCTAssertTrue(paused.waitForExistence(timeout: 10), "no paused row")
        inBothOrientations {
            paused.swipeLeft(velocity: .slow)
            pause(0.6)
            snap("schedules-paused-swipe")
            paused.swipeRight()
        }
        tap(paused, "the paused row")
        XCTAssertTrue(element("cron.detail").waitForExistence(timeout: 10), "the schedule page did not open")
        inBothOrientations {
            pause(0.8)
            snap("schedule-detail-paused")
        }
    }

    func testNewChat() throws {
        expect("chat-new-empty", "chat-new-keyboard")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        tap(newChatButton(), "the new chat button")
        let composer = element("composer.text")
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "the composer did not appear")
        inBothOrientations {
            pause(0.8)
            snap("chat-new-empty")
            composer.tap()
            pause(1.2)
            snap("chat-new-keyboard")
            dragKeyboardAway()
        }
    }

    /// The new chat button: in the navigation bar.
    private func newChatButton() -> XCUIElement { element("chats.new") }
}

extension AuditCase {
    /// The folder button in the bar (a menu button: matched by its label, which the toolbar keeps when the identifier goes).
    var projectsButton: XCUIElement { app.buttons["Projects"].firstMatch }

    /// The Projects screen: the folder button toggles the grouping, its long-press menu has "Projects…".
    func openProjectsScreen() {
        projectsButton.press(forDuration: 1.0)
        tap(app.buttons["Projects…"].firstMatch, "the Projects… item")
    }
}
