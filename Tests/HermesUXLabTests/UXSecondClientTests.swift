// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Another device (the python gateway client) acts on the chat the phone has open: sends, stops, edits, renames, deletes,
/// answers an approval or a question that the phone is showing.
@MainActor
final class UXSecondClientTests: UXCase {
    func testOtherDeviceActsOnTheOpenChatsTurn() throws {
        try step("otherDeviceSendsIntoOpenChat") { try otherDeviceSendsIntoOpenChat() }
        try step("otherDeviceStopsPhoneTurn") { try otherDeviceStopsPhoneTurn() }
        try step("bothDevicesSendAtOnce") { try bothDevicesSendAtOnce() }
    }

    func testOtherDeviceEdits() throws {
        try step("otherDeviceEditsOpenChat") { try otherDeviceEditsOpenChat() }
        try step("otherDeviceEditsWhileItsTurnRuns") { try otherDeviceEditsWhileItsTurnRuns() }
    }

    func testCardsAnsweredOrLeftAlone() throws {
        try step("approvalAnsweredOnAnotherDevice") { try approvalAnsweredOnAnotherDevice() }
        try step("clarifyAnsweredOnAnotherDevice") { try clarifyAnsweredOnAnotherDevice() }
        try step("clarifyLeftUnanswered") { try clarifyLeftUnanswered() }
    }

    func testOtherDeviceRenamesDeletesAndChurns() throws {
        try step("otherDeviceRenamesThenDeletes") { try otherDeviceRenamesThenDeletes() }
        try step("chatListChurnWhileChatOpen") { try chatListChurnWhileChatOpen() }
    }

    private func otherDeviceSendsIntoOpenChat() throws {
        let chat = startOnFixture("other-sends")
        let text = marker("fromother endless")
        UXHost.client("send", chat.storedID, text)
        XCTAssertTrue(waitRunning(20), "the phone does not show the turn another device started (no Stop)")
        // The other device's message shows up as a user bubble without a reload and while the turn still runs (it only ends when it
        // is stopped below). No event carries it: the phone reads the stored rows, which took 13 s on a starved CI runner.
        if !waitPaced(45, every: 0.5, { self.shownUserTexts.contains { $0.contains(text) } }) {
            finding("sync", "the message another device sent did not appear in the open chat while its turn ran (45 s)")
        }
        pause(3)
        shot("other-streaming")
        checkChatScreen("another device's turn streams in")
        stopButton.tap()
        verifySettled(chat, "another device's turn, stopped here", unique: [text])
    }

    private func otherDeviceStopsPhoneTurn() throws {
        let chat = startOnFixture("other-stops")
        sendAndWait(marker("phoneturn hold"))
        pause(2)
        UXHost.client("stop", chat.storedID)
        if !wait(20, { !self.stopButton.exists }) {
            finding("stale", "another device stopped the turn but the phone still shows it running 20 s later")
            stopButton.tap()
        }
        pause(2)
        shot("after-remote-stop")
        checkIdle("another device stopped the turn")
        checkChatScreen("another device stopped the turn")
        checkMatchesServer(chat, "another device stopped the turn")
    }

    private func otherDeviceEditsOpenChat() throws {
        let chat = fixtureChat("other-edits", send: "short hello")
        UXHost.client("send", chat.storedID, "second short", "--wait")
        waitServerIdle(chat)
        startIfNeeded()
        open(chat)
        before()
        let rows = serverHistory(chat)
        guard let first = rows.first(where: { $0.role == "user" }) else { return XCTFail("no stored user row") }
        let edited = marker("edited short")
        // A refused edit leaves the server's history as it was: no verdict about the app, the harness did not drive the scenario.
        let edit = UXHost.client("edit", chat.storedID, String(first.id), edited, "--wait")
        guard edit.ok else { return XCTFail("the second device's edit failed: \(edit.out)") }
        // The phone must follow: the old turns are replaced by the edited one.
        let followed = wait(25) { self.shownUserTexts.contains { $0.contains(edited) } && !self.shownUserTexts.contains { $0.contains("second short") } }
        if !followed { finding("sync", "after another device edited the first message, the phone still shows the old history (25 s): \(shownUserTexts.map { String($0.prefix(20)) })") }
        _ = waitIdle(60)
        shot("after-remote-edit")
        checkChatScreen("another device edited the chat")
        checkMatchesServer(chat, "another device edited the chat")
    }

    /// The same edit, but its turn does not end on its own: the old turns must not stay above the new reply for as long as the
    /// turn runs (the phone used to wait for the turn's end before it replaced them).
    private func otherDeviceEditsWhileItsTurnRuns() throws {
        let chat = fixtureChat("other-edits-running", send: "short hello")
        UXHost.client("send", chat.storedID, "second short", "--wait")
        waitServerIdle(chat)
        startIfNeeded()
        open(chat)
        before()
        guard let first = serverHistory(chat).first(where: { $0.role == "user" }) else { return XCTFail("no stored user row") }
        let edited = marker("edited hold")
        // No `--wait`: the turn only ends when it is stopped.
        let edit = UXHost.client("edit", chat.storedID, String(first.id), edited)
        guard edit.ok else { return XCTFail("the second device's edit failed: \(edit.out)") }
        XCTAssertTrue(waitRunning(20), "the phone does not show the turn the edit started (no Stop)")
        let followed = wait(25) { self.shownUserTexts.contains { $0.contains(edited) } && !self.shownUserTexts.contains { $0.contains("second short") } }
        if !followed { finding("sync", "after another device edited the first message, the phone still shows the old history while the edit's turn runs (25 s): \(shownUserTexts.map { String($0.prefix(20)) })") }
        shot("edited-while-running")
        checkChatScreen("another device's edit, its turn running")
        stopButton.tap()
        verifySettled(chat, "another device's edit, stopped here", unique: [edited])
    }

    private func otherDeviceRenamesThenDeletes() throws {
        let chat = startOnFixture("other-rename-delete")
        let renamed = "UX renamed \(runTag)"
        UXHost.client("rename", chat.storedID, renamed)
        if !wait(15, { self.tree()?.first("chat.title")?.label.contains(renamed) == true }) {
            finding("sync", "another device renamed the chat but the open chat's header still reads '\(tree()?.first("chat.title")?.label ?? "?")' after 15 s")
        }
        checkChatScreen("renamed from another device")
        shot("renamed")
        UXHost.client("delete", chat.storedID)
        pause(6)
        shot("deleted-elsewhere")
        checkAlive("the open chat was deleted elsewhere")
        checkResponsive("the open chat was deleted elsewhere")
        note("after the remote delete the phone shows: \(tree()?.exists("chat.transcript") == true ? "the transcript" : "no transcript"), gone page: \(tree()?.exists(prefix: "chat.gone") ?? false)")
        // Typing into a chat that no longer exists must fail visibly, not hang.
        if element("composer.text").exists {
            typeDraft(marker("into the void short"))
            tapSendNow()
            pause(5)
            shot("send-into-deleted")
            checkAlive("sent into a deleted chat")
            checkResponsive("sent into a deleted chat")
        }
        popToRoot("chats.list")
        XCTAssertTrue(element("chats.list").appears(15), "no way back to the list from a deleted chat")
        pause(2)
        if app.buttons["chat.row.\(chat.storedID)"].exists { finding("stale", "the chat deleted on another device is still in the list") }
    }

    private func approvalAnsweredOnAnotherDevice() throws {
        let chat = startOnFixture("approval-elsewhere")
        sendAndWait(marker("approve please"))
        XCTAssertTrue(app.buttons["approval.once"].firstMatch.appears(Self.cardBudget), "the approval card never showed on the phone")
        before()
        UXHost.client("answer", chat.storedID, "once", "--kind", "approval", timeout: 60)
        if !wait(25, { self.tree()?.exists("approval.once") == false }) {
            finding("stale", "the approval was answered on another device but the card is still on the phone 25 s later")
            if app.buttons["approval.once"].firstMatch.exists { app.buttons["approval.once"].firstMatch.tap() }
        }
        shot("after-remote-approval")
        checkChatScreen("approval answered elsewhere")
        verifySettled(chat, "approval answered elsewhere")
    }

    private func clarifyAnsweredOnAnotherDevice() throws {
        let chat = startOnFixture("clarify-elsewhere")
        sendAndWait(marker("clarify please"))
        XCTAssertTrue(waitPaced(Self.cardBudget, every: 0.5) { self.tree()?.exists("clarify.skip") == true }, "the clarify card never showed")
        shot("clarify-card")
        checkChatScreen("clarify card shown")
        checkKeyboard("clarify card shown")
        UXHost.client("answer", chat.storedID, "Green", "--kind", "clarify", timeout: 60)
        if !wait(25, { self.tree()?.exists("clarify.skip") == false }) {
            finding("stale", "the question was answered on another device but its card is still on the phone 25 s later")
        }
        verifySettled(chat, "clarify answered elsewhere")
    }

    private func clarifyLeftUnanswered() throws {
        let chat = startOnFixture("clarify-unanswered")
        sendAndWait(marker("clarify typed please"))
        XCTAssertTrue(waitPaced(Self.cardBudget, every: 0.5) { self.tree()?.exists("clarify.skip") == true }, "the clarify card never showed")
        // The card sits there while the phone is touched in other ways (scroll, rotate, background): nothing may change it.
        for step in 0..<3 {
            pause(10)
            checkChatScreen("clarify card, \(step * 10 + 10) s")
        }
        rotate(landscape: true)
        checkChatScreen("clarify card in landscape")
        checkLayout("clarify card in landscape")
        shot("clarify-landscape")
        rotate(landscape: false)
        goHome()
        pause(3)
        foreground()
        XCTAssertTrue(tree()?.exists("clarify.skip") == true, "the clarify card vanished after a background round trip without being answered")
        if app.buttons["clarify.skip"].exists { app.buttons["clarify.skip"].tap() }
        verifySettled(chat, "clarify skipped", timeout: 60)
    }

    private func bothDevicesSendAtOnce() throws {
        let chat = startOnFixture("both-send")
        let mine = marker("mine short"), theirs = marker("theirs short")
        typeDraft(mine)
        UXHost.client("send", chat.storedID, theirs, async: true)
        tapSendNow()
        pause(2)
        checkChatScreen("both devices sent")
        verifySettled(chat, "both devices sent", unique: [mine, theirs])
        let stored = serverHistory(chat).filter { $0.role == "user" }.map(\.text)
        for text in [mine, theirs] where stored.filter({ $0.contains(text) }).count != 1 {
            finding("data-loss", "'\(text)' is stored \(stored.filter { $0.contains(text) }.count) times after both devices sent at once")
        }
    }

    private func chatListChurnWhileChatOpen() throws {
        let chat = startOnFixture("list-churn")
        // Other devices create and rename chats while this one is open: the open chat must not flicker or lose its place.
        guard let before = tree() else { return XCTFail("no tree") }
        let frames = (before.first("chat.title")?.frame, before.first("composer.text")?.frame)
        for index in 0..<3 {
            _ = fixtureChat("churn\(index)", send: "short hello", wait: false)
            pause(1)
        }
        UXHost.client("spam-events", chat.storedID, "--seconds", "6", async: true)
        pause(7)
        checkChatScreen("list churn")
        if let after = tree() {
            if let t = frames.0, let a = after.first("chat.title")?.frame, abs(t.minX - a.minX) > 1.5 || abs(t.width - a.width) > 1.5 { finding("header", "the open chat's title moved from \(fmt(t)) to \(fmt(a)) while other chats changed") }
            if let c = frames.1, let a = after.first("composer.text")?.frame, abs(c.minY - a.minY) > 1.5 { finding("layout", "the composer moved from \(fmt(c)) to \(fmt(a)) while other chats changed") }
        }
        checkMatchesServer(chat, "list churn")
    }
}
// swiftlint:enable line_length
