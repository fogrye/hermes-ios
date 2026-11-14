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
        expect("chats-list", "chats-pinned", "chats-list-end", "chats-search", "chats-search-empty", "chats-view-options")
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        pause(2)
        inBothOrientations {
            scrollToTop(rowPrefix: "chat.row.")
            snap("chats-list")
            // A slow drag leaves a date header pinned under the bar with rows passing under it.
            scroll(up: true, fast: false)
            snap("chats-pinned")
            scrollToEnd(rowPrefix: "chat.row.")
            snap("chats-list-end")
            checkClearsTabBar(rowPrefix: "chat.row.", "Chats list end")
            scrollToTop(rowPrefix: "chat.row.")
            let search = app.revealChatSearch()
            search.tap()
            pause(1)
            snap("chats-search")
            search.typeText("zzzz-nothing")
            pause(1.5)
            snap("chats-search-empty")
            closeSearch()
            scrollToTop(rowPrefix: "chat.row.")
            tap(element("chats.group"), "the view options button")
            snap("chats-view-options")
            tapAway()
        }
    }

    func testBots() throws {
        expect("bots", "bots-end", "bots-new-menu")
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        inBothOrientations {
            scrollToTop(rowPrefix: "bot.row.")
            snap("bots")
            scrollToEnd(rowPrefix: "bot.row.")
            snap("bots-end")
            checkClearsTabBar(rowPrefix: "bot.row.", "Bots list end")
            scrollToTop(rowPrefix: "bot.row.")
            tap(element("bots.new"), "the new button")
            snap("bots-new-menu")
            tapAway()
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
            let name = element("cron.editor.name")
            if name.exists {
                name.tap()
                pause(1.2)
                snap("schedule-editor-keyboard")
            }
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

    /// The new chat button: floating over the list in portrait, in the navigation bar on a short window.
    private func newChatButton() -> XCUIElement { element("chats.new") }
}
