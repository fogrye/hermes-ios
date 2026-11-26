import XCTest

/// The chat header in every state: idle, working, waiting for the user, connecting and offline, for a short and a long title,
/// a Bot Chat and a group chat, in portrait and landscape. One shot per state (`audit-<tag>-header-<state>-<orientation>.png`);
/// the tag carries the device, the OS, the appearance and the text size, which the caller sets before the run
/// (`xcrun simctl ui <udid> appearance|content_size`).
///
/// Needs two chats on the audit dashboard whose titles start with "Hdr short" and "Hdr long" (seeded with
/// `hermes sessions rename`; the long one overflows the bar). The offline test asks the host to stop and start the dashboard
/// through a file in `HERMES_AUDIT_CMDDIR` (the host's watcher runs `audit-stack.sh <word>` and moves the file away).
@MainActor
final class HeaderAuditTests: AuditCase {
    private static let shortChat = "Hdr short"
    private static let longChat = "Hdr long"

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
    }

    /// The shot in portrait, then (when `landscape`) the same state turned on its side.
    private func snapBoth(_ name: String, landscape: Bool = true) {
        // The composer holds the keyboard after a send; with it up the bar steps aside in landscape (hidesBarWhileTyping).
        dragKeyboardAway()
        snap("header-\(name)")
        guard landscape else { return }
        rotate(landscape: true)
        snap("header-\(name)")
        rotate(landscape: false)
    }

    private func stopTurn() {
        let stop = app.buttons["composer.stop"]
        if stop.waitForExistence(timeout: 5) { stop.tap() }
        _ = UITestSupport.waitUntil(timeout: 30) { !stop.exists }
        pause(1.0)
    }

    private func settle() {
        _ = element("chat.context").waitForExistence(timeout: 10)
        pause(1.2)
    }

    func testStates() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20))
        pause(1.5)
        for (name, keyword) in [("short", Self.shortChat), ("long", Self.longChat)] {
            openChat(keyword)
            settle()
            snapBoth("\(name)-idle")
            expectLabel(of: "chat.title", contains: "Hdr", excludes: ["Working", "Waiting", "Offline", "Connecting"])
            scroll(up: false)
            snapBoth("\(name)-scrolled", landscape: false)
            jumpToEnd()
            send("hold please")
            _ = app.buttons["composer.stop"].waitForExistence(timeout: 20)
            pause(2.5)
            snapBoth("\(name)-working")
            expectLabel(of: "chat.header.state", contains: "Working")
            stopTurn()
            snapBoth("\(name)-idle-again", landscape: false)
            expectLabel(of: "chat.title", contains: "Hdr", excludes: ["Working", "Waiting"])
            send("clarify please")
            pause(3.0)
            snapBoth("\(name)-waiting")
            expectLabel(of: "chat.header.state", contains: "Waiting for you")
            stopTurn()
            popToRoot("chats.list")
        }
    }

    func testBotAndRoom() {
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20))
        pause(1.5)
        let row = app.elements(withIdentifierPrefix: "bot.row.").firstMatch
        tap(row, "the first bot's row")
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 12))
        settle()
        snapBoth("bot-idle")
        send("hold please")
        _ = app.buttons["composer.stop"].waitForExistence(timeout: 20)
        pause(2.5)
        snapBoth("bot-working")
        stopTurn()
        send("clarify please")
        pause(3.0)
        snapBoth("bot-waiting")
        stopTurn()
        popToRoot("bots.list")
        // The group chat (made once when there is none).
        if !app.elements(withIdentifierPrefix: "room.row.").firstMatch.waitForExistence(timeout: 4) {
            tap(element("bots.new.room"), "the new group chat button", timeout: 5)
            let name = element("newRoom.name")
            type("Header room", into: name, "the room name field")
            name.typeText("\n")
            pause(0.6)
            for member in app.elements(withIdentifierPrefix: "newRoom.bot.").allElementsBoundByIndex.prefix(2) { member.tap() }
            pause(0.8)
            tap(element("newRoom.create"), "the Create button")
            XCTAssertTrue(element("room.composer").waitForExistence(timeout: 15))
            popToRoot("bots.list")
        }
        tap(app.elements(withIdentifierPrefix: "room.row.").firstMatch, "the room row")
        XCTAssertTrue(element("room.composer").waitForExistence(timeout: 12))
        pause(2.0)
        snapBoth("room-idle")
        // A member works on a message to the whole room (the mock holds the turn until it is stopped).
        type("@all hold please", into: element("room.composer"), "the room composer")
        tap(element("room.send"), "the room's send button")
        _ = element("room.stop").waitForExistence(timeout: 30)
        pause(4.0)
        snapBoth("room-working")
        if element("room.stop").exists { element("room.stop").tap() }
        pause(1.5)
    }

    /// The host stops the dashboard (the app's socket goes from connected to reconnecting to offline) and starts it again.
    func testConnection() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20))
        pause(1.5)
        openChat(Self.shortChat)
        settle()
        snapBoth("short-connected", landscape: false)
        hostCommand("dash-stop")
        pause(0.5)
        for step in 1...4 {
            snap("header-short-down-\(step)")
            pause(2.0)
        }
        pause(8.0)
        snapBoth("short-offline")
        // A stopped server leaves the socket reconnecting: "Connecting…" ("Offline" is a disconnected socket, no retry).
        expectLabel(of: "chat.header.state", contains: "Connecting")
        hostCommand("dash-start")
        for step in 1...3 {
            pause(2.0)
            snap("header-short-up-\(step)")
        }
        pause(6.0)
        snapBoth("short-reconnected", landscape: false)
        expectLabel(of: "chat.title", contains: "Hdr", excludes: ["Offline", "Connecting"])
    }

    /// What VoiceOver reads for the header: "Title, agent" on the title, the state on its own element.
    private func expectLabel(of identifier: String, contains word: String, excludes: [String] = []) {
        let label = element(identifier).label
        XCTAssertTrue(label.contains(word), "the header reads '\(label)', expected '\(word)'")
        for other in excludes { XCTAssertFalse(label.contains(other), "the header reads '\(label)', not expected '\(other)'") }
    }

    /// Opens, works, stops: the whole transition is on a screen recording the caller stepped frame by frame.
    func testTransition() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20))
        pause(1.5)
        openChat(Self.shortChat)
        settle()
        print("HDRFLOW idle \(Date().timeIntervalSince1970)")
        pause(2.0)
        send("hold please")
        print("HDRFLOW sent \(Date().timeIntervalSince1970)")
        _ = app.buttons["composer.stop"].waitForExistence(timeout: 20)
        pause(4.0)
        print("HDRFLOW stop \(Date().timeIntervalSince1970)")
        app.buttons["composer.stop"].tap()
        pause(5.0)
        print("HDRFLOW end \(Date().timeIntervalSince1970)")
    }

    private func hostCommand(_ word: String) {
        let directory = ProcessInfo.processInfo.environment["HERMES_AUDIT_CMDDIR"] ?? ""
        guard !directory.isEmpty else { return XCTFail("HERMES_AUDIT_CMDDIR is not set") }
        let path = "\(directory)/cmd"
        try? word.write(toFile: path, atomically: true, encoding: .utf8)
        let done = UITestSupport.waitUntil(timeout: 60) { !FileManager.default.fileExists(atPath: path) }
        XCTAssertTrue(done, "the host did not run '\(word)'")
    }
}
