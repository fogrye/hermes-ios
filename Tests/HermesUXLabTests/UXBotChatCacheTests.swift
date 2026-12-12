// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// An agent's Bot Chat is a hidden session: the chat list never holds it, so its saved copy follows the Bots list (its stamp
/// says when the copy is out of date, its pinned and newest agents are kept warm) and the screen (a chat that took live
/// events refetches its copy when it closes). Each scenario ends offline or after a relaunch, where only the saved copy can
/// answer: the Bot Chat must open complete, on the place it was left at, never as "Not available offline".
@MainActor
final class UXBotChatCacheTests: UXCase {
    /// The agents the scenarios use: the stack seeds them without any chat, and each scenario gets one of its own (an agent has
    /// one Bot Chat for good, so a scenario run twice on one stack finds the first run's chat there).
    private let readAgent = "fable"
    private let offlineAgent = "echo"
    private let primedAgent = "delta"
    private let usedAgent = "cipher"

    // MARK: Fixtures

    /// The agent's Bot Chat with `turns` long answers (several screens of history), made by the second client. A Bot Chat the
    /// stack already holds (an earlier run) is used as it is.
    private func seedBotChat(_ agent: String, turns: Int = 8) {
        _ = fixtureChat("botcache-anchor")  // the launch waits for the Chats list, which an empty account does not draw
        let made = UXHost.call("client", args: ["--profile", agent, "create", "--hidden", "--title", "Bot Chat"], timeout: 60)
        guard let id = jsonString(made.out, "stored_id") else {
            note("\(agent) already has a Bot Chat (\(made.out.prefix(80)))")
            return
        }
        for turn in 1...turns {
            UXHost.call("client", args: ["--profile", agent, "send", id, "\(marker("botcache")) turn \(turn) please give a long answer", "--wait"], timeout: 90)
        }
    }

    private func openBotChat(_ agent: String) {
        popToRoot("bots.list")
        if !element("bots.list").exists { openTab("bots") }
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the Bots list did not appear")
        tap(element("bot.row.\(agent)"), "the \(agent) row")
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 12), "the \(agent) Bot Chat did not open")
        pause(1.2)
    }

    /// Reads back a chat from the middle: the reader goes up the history and rests there.
    private func scrollIntoTheHistory() -> [String] {
        for _ in 0..<4 {
            scroll(up: false, in: element("chat.transcript"))
            pause(0.3)
        }
        pause(2)  // a scroll that comes to rest is reported, and kept
        return shownUserTexts
    }

    /// The saved copy reaches the disk (its own timer is two seconds), the app is killed and comes back from its caches.
    private func killAndRelaunch(offline: Bool) {
        pause(4)
        app.terminate()
        pause(1)
        if offline { UXHost.stack("dash-stop") }
        pause(1)
        start(reset: false)
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the list did not come back after the relaunch")
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the Bots list did not come back")
    }

    /// The reader is on the place they left when most of the bubbles they saw are still on screen.
    private func samePlace(_ before: [String], _ after: [String]) -> Bool {
        let shared = Set(before).intersection(after).count
        return !before.isEmpty && shared >= max(1, before.count - 1)
    }

    // MARK: Scenarios

    func testBotChatReopensOnItsPlaceAfterARelaunch() throws {
        seedBotChat(readAgent)
        start()
        openBotChat(readAgent)
        let left = scrollIntoTheHistory()
        note("on screen when the Bot Chat was left: \(left.map { String($0.suffix(30)) })")
        XCTAssertFalse(left.isEmpty, "no message on screen in the middle of the history")
        XCTAssertFalse(left.contains { $0.contains("turn 8") }, "the reader never left the end")
        shot("left-in-the-middle")
        goBack()
        killAndRelaunch(offline: false)

        checkFirstPaint(["chat.transcript", "composer.text", "chat.title"], when: "a Bot Chat reopened from its saved copy", over: 3) {
            element("bot.row.\(readAgent)").tap()
        }
        shot("reopened")
        let now = shownUserTexts
        note("on screen after the relaunch: \(now.map { String($0.suffix(30)) })")
        if !samePlace(left, now) {
            finding("position", "the Bot Chat reopened somewhere else than the reader left it: \(left.map { String($0.suffix(12)) }) before, \(now.map { String($0.suffix(12)) }) after the server's copy landed")
        }
        checkChatScreen("a Bot Chat reopened on its place")
    }

    func testBotChatOpensOfflineOnItsPlace() throws {
        seedBotChat(offlineAgent)
        start()
        openBotChat(offlineAgent)
        let left = scrollIntoTheHistory()
        XCTAssertFalse(left.isEmpty, "no message on screen in the middle of the history")
        goBack()
        killAndRelaunch(offline: true)

        element("bot.row.\(offlineAgent)").tap()
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 12), "the Bot Chat did not open offline")
        pause(1.5)
        shot("offline-reopened")
        if element("chat.offline").exists { finding("cache", "a Bot Chat that was opened and read here says \"Not available offline\": its saved copy was not found (wrong key, or never saved)") }
        let now = shownUserTexts
        if !samePlace(left, now) {
            finding("position", "offline, the Bot Chat did not open on the place it was left at: \(left.map { String($0.suffix(12)) }) before, \(now.map { String($0.suffix(12)) }) after")
        }
        checkChatScreen("a Bot Chat opened offline from its saved copy")
    }

    /// A Bot Chat the phone never opened: the Bots list warmed it when the roster loaded.
    func testBotChatNeverOpenedHereOpensOffline() throws {
        seedBotChat(primedAgent)
        start()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the list did not show")
        pause(10)  // the roster loads, the Bot Chats are fetched in the background and reach the disk
        killAndRelaunch(offline: true)

        element("bot.row.\(primedAgent)").tap()
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 12) || element("chat.offline").waitForExistence(timeout: 2), "the Bot Chat did not open")
        pause(1.5)
        shot("offline-never-opened")
        if element("chat.offline").exists { finding("cache", "a Bot Chat that was never opened here is not kept warm: offline it says \"Not available offline\"") }
        // At the end of the history a long reply can fill the screen with no user bubble on it: any message counts.
        let anyMessage = !shownUserTexts.isEmpty || !(tree()?.assistantBlocks.isEmpty ?? true)
        if !anyMessage && !element("chat.offline").exists { finding("cache", "the Bot Chat opened offline with no message on screen") }
        checkChatScreen("a Bot Chat nobody opened here, offline")
    }

    /// The case that used to lose the copy: a message sent from the phone makes the chat take live events, which outdate the
    /// copy it was opened from; leaving the chat dropped it and nothing brought it back.
    func testBotChatKeepsItsCopyAfterASend() throws {
        seedBotChat(usedAgent)
        start()
        openBotChat(usedAgent)
        let text = marker("botsend short")
        sendAndWait(text, running: false)
        _ = waitIdle(60)
        goBack()
        killAndRelaunch(offline: true)

        element("bot.row.\(usedAgent)").tap()
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 12) || element("chat.offline").waitForExistence(timeout: 2), "the Bot Chat did not open")
        pause(1.5)
        shot("offline-after-send")
        if element("chat.offline").exists {
            finding("cache", "a Bot Chat that was used here is \"Not available offline\": leaving it after live events dropped its saved copy for good")
        } else if !shownUserTexts.contains(where: { $0.contains(text) }) {
            finding("cache", "the Bot Chat's saved copy is older than the message sent from the phone (\(shownUserTexts.map { String($0.suffix(14)) }) on screen)")
        }
        checkChatScreen("a Bot Chat used here, opened offline")
    }
}
// swiftlint:enable line_length
