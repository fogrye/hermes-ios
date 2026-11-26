// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// The Chats list under hurried hands: pin / archive / rename / delete with undo spam, search while the list refreshes,
/// deleting a chat that is streaming.
@MainActor
final class UXListTests: UXCase {
    private func serverRow(_ chat: UXChat) -> [String: Any]? {
        let reply = UXHost.client("sessions", timeout: 40)
        guard let start = reply.out.firstIndex(of: "["), let data = String(reply.out[start...]).data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return rows.first { ($0["id"] as? String) == chat.storedID }
    }

    private func row(_ chat: UXChat) -> XCUIElement { app.buttons["chat.row.\(chat.storedID)"] }

    private func listReady(_ chat: UXChat) {
        start()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30))
        XCTAssertTrue(row(chat).waitForExistence(timeout: 20), "no row for \(chat.title)")
        before()
    }

    func testPinSpam() throws {
        let chat = fixtureChat("pin-spam", send: "short hello")
        listReady(chat)
        let toggles = 5
        for _ in 0..<toggles {
            row(chat).swipeRight()
            let action = app.buttons["Pin"].firstMatch.exists ? app.buttons["Pin"].firstMatch : app.buttons["Unpin"].firstMatch
            if action.waitForExistence(timeout: 3) { action.tap() }
            pause(0.35)
        }
        pause(3)
        shot("after-pin-spam")
        checkAlive("pin spam")
        // Five toggles: pinned. The section header says so and the server agrees.
        let pinnedSection = tree()?.exists("chats.section.pinned") ?? false
        if !pinnedSection { finding("state", "after \(toggles) pin toggles the chat is not in a Pinned section (expected pinned)") }
        let server = serverRow(chat)
        if let pinned = server?["pinned"] as? Bool, !pinned { note("the server does not list the chat as pinned (pins are local first, by design)") }
        let rowsInList = app.buttons.matching(identifier: "chat.row.\(chat.storedID)").count
        if rowsInList != 1 { finding("duplicate", "the chat is listed \(rowsInList) times after pin spam") }
    }

    func testArchiveAndDeleteUndoSpam() throws {
        let chat = fixtureChat("undo-spam", send: "short hello")
        listReady(chat)
        // Archive then undo, three times in a row.
        for round in 0..<3 {
            row(chat).swipeLeft()
            let archive = app.buttons["Archive"].firstMatch
            guard archive.waitForExistence(timeout: 3) else { finding("swipe", "no Archive action after swiping the row (round \(round))"); break }
            archive.tap()
            let undo = app.buttons["undo.toast.undo"].firstMatch
            if undo.waitForExistence(timeout: 3) { undo.tap() } else { finding("undo", "no Undo toast after Archive (round \(round))") }
            pause(0.6)
        }
        pause(2)
        shot("after-archive-undo-spam")
        if !row(chat).exists { finding("undo", "the chat is gone from the list after three Archive + Undo rounds") }
        checkAlive("archive undo spam")
        var server = serverRow(chat)
        if server == nil { finding("undo", "the server no longer lists the chat after Archive + Undo ×3 (archived state stuck)") }
        // Delete then undo, then delete for good.
        if row(chat).exists {
            row(chat).swipeLeft()
            if app.buttons["Delete"].firstMatch.waitForExistence(timeout: 3) {
                app.buttons["Delete"].firstMatch.tap()
                pause(0.4)
                if app.buttons["undo.toast.undo"].firstMatch.waitForExistence(timeout: 3) { app.buttons["undo.toast.undo"].firstMatch.tap() }
                pause(2)
                if !row(chat).exists { finding("undo", "the chat is gone after Delete + Undo") }
                server = serverRow(chat)
                if server == nil { finding("undo", "the server lost the chat after Delete + Undo") }
            }
        }
        checkAlive("delete undo")
    }

    func testRenameFromContextMenuThenOpen() throws {
        let chat = fixtureChat("rename-menu", send: "short hello")
        listReady(chat)
        row(chat).press(forDuration: 1.2)
        let rename = app.buttons["Rename…"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "no Rename in the row's menu")
        rename.tap()
        let field = element("rename.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the rename sheet did not open")
        field.tap()
        let new = "UX ren \(runTag)"
        // Replace the text: select all by a long press is flaky; delete the old title by typing backspaces.
        if let current = field.value as? String, !current.isEmpty { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count)) }
        field.typeText(new)
        pause(0.5)
        checkKeyboard("rename sheet")
        shot("rename-sheet")
        app.buttons["rename.save"].tap()
        pause(2.5)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "chat.row.\(chat.storedID)", new)).firstMatch.waitForExistence(timeout: 8),
                      "the list row does not show the new title")
        if let title = serverRow(chat)?["title"] as? String, title != new { finding("state", "the server title is '\(title)', the app shows '\(new)'") }
        row(chat).tap()
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 15))
        pause(1)
        if let header = tree()?.first("chat.title")?.label, !header.contains(new) { finding("state", "the chat header reads '\(header)' after the rename to '\(new)'") }
        checkChatScreen("renamed chat opened")
    }

    func testSearchWhileListRefreshes() throws {
        let chat = fixtureChat("searchable", send: "short hello")
        listReady(chat)
        let field = app.revealChatSearch()
        field.tap()
        // Type a query while other devices keep adding chats (each fires a list refresh).
        for index in 0..<3 { _ = fixtureChat("searchable-extra\(index)", send: "short hello", wait: false) }
        field.typeText("searchable")
        pause(1)
        for index in 3..<6 { _ = fixtureChat("searchable-extra\(index)", send: "short hello", wait: false) }
        pause(4)
        shot("search-results")
        checkAlive("search while the list refreshes")
        let status = tree()?.first("chats.searchStatus")?.label ?? ""
        note("search status line: '\(status)'")
        if status.contains("searching") { finding("stale", "the search status still says 'searching…' 4 s after the last keystroke: '\(status)'") }
        let rows = tree()?.all(prefix: "chat.row.").filter { $0.type == .button }.count ?? 0
        if rows < 1 { finding("search", "no result rows for 'searchable' while the list was refreshing") }
        // Clear and close: the full list returns.
        closeSearch()
        pause(1.5)
        if !element("chats.list").exists { finding("search", "the chat list is missing after closing search") }
        checkAlive("search closed")
    }

    func testDeleteChatWhileItStreams() throws {
        let chat = startOnFixture("delete-streaming")
        // `hold`: a turn that never ends on its own, so the server refuses to delete the chat unless the app stops it first.
        sendAndWait(marker("deltest hold"))
        pause(2)
        tap(element("chat.menu"), "the chat menu")
        let sub = app.buttons["chat.menu.chat"].firstMatch
        if sub.waitForExistence(timeout: 4) { sub.tap(); pause(0.6) }
        var delete = app.buttons["chat.menu.delete"].firstMatch
        shot("chat-menu-while-streaming")
        if delete.waitForExistence(timeout: 3) {
            delete.tap()
            pause(1)
            shot("delete-confirm")
        } else {
            // The chat's own menu does not offer Delete while a turn runs: delete from the list instead.
            note("no Delete in the chat menu while a turn streams: deleted from the list")
            tapAway()
            goBack()
            XCTAssertTrue(element("chats.list").waitForExistence(timeout: 10))
            row(chat).swipeLeft()
            delete = app.buttons["Delete"].firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: 4), "no Delete swipe action on the streaming chat's row")
            delete.tap()
            pause(1)
        }
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Delete' OR identifier == 'chat.confirm'")).firstMatch
        if confirm.waitForExistence(timeout: 4) { confirm.tap() }
        pause(3)
        shot("after-delete")
        checkAlive("deleted a streaming chat")
        checkResponsive("deleted a streaming chat")
        let onList = element("chats.list").waitForExistence(timeout: 10) || app.staticTexts["No chats yet"].exists
        if !onList { finding("navigation", "after deleting the open chat the app is not back on the list") }
        // The toast's window is 5 s, then the stop and the delete: wait it out.
        pause(9)
        shot("after-window")
        if app.staticTexts["Delete failed"].exists { finding("delete", "the app says 'Delete failed' for a streaming chat") }
        if row(chat).exists { finding("stale", "the deleted chat is still in the list") }
        if serverRow(chat) != nil { finding("data", "the server still lists the chat the app deleted") }
        // A stray turn must not resurrect it.
        pause(8)
        if serverRow(chat) != nil { finding("data", "the deleted chat came back on the server (its running turn re-created it)") }
        if row(chat).exists { finding("stale", "the deleted chat reappeared in the list after its turn finished") }
    }
}
// swiftlint:enable line_length
