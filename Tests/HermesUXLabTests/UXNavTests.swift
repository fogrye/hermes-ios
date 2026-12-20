// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Navigation done at the wrong moment: back swipes while streaming, opening a chat mid-turn, links to chats that are gone,
/// sheets on top of sheets, a model change under a running turn.
@MainActor
final class UXNavTests: UXCase {
    func testSendThenBackSwipeAtOnce() throws {
        let chat = startOnFixture("send-then-back")
        let text = marker("sbk drip")
        typeDraft(text)
        tapSendNow()
        edgeSwipe(to: 0.85, hold: 0)
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 10), "the list did not come back")
        pause(1.5)
        checkAlive("after send + back swipe")
        let rows = app.buttons.matching(identifier: "chat.row.\(chat.storedID)").count
        if rows != 1 { finding("duplicate", "the chat has \(rows) rows in the list after send + back swipe") }
        if app.keyboards.firstMatch.exists, app.keyboards.firstMatch.frame.minY < 800 {
            finding("stale", "the keyboard is still up on the chat list after the back swipe")
        }
        shot("list-after-back")
        open(chat)
        checkChatScreen("reopened after send + back swipe")
        if isRunning { stopButton.tap() }
        _ = waitIdle(60)
        checkIdle("send + back swipe settled")
        checkMatchesServer(chat, "send + back swipe")
        let sent = serverHistory(chat).filter { $0.role == "user" && $0.text.contains(text) }
        if sent.count != 1 { finding("data-loss", "the message sent just before the back swipe is stored \(sent.count) times") }
    }

    func testBackSwipeCancelledMidStream() throws {
        let chat = startOnFixture("back-cancel-stream")
        sendAndWait(marker("bcs drip"))
        pause(2)
        guard let before = tree() else { return XCTFail("no tree") }
        let frames = headerFrames(before)
        edgeSwipe(to: 0.2, hold: 0.6)  // let go before half: the chat stays
        pause(1.5)
        checkLayout("after a cancelled back swipe while streaming")
        guard let after = tree() else { return XCTFail("no tree after") }
        compareHeader(frames, headerFrames(after), "cancelled back swipe while streaming")
        XCTAssertTrue(after.exists("chat.transcript"), "the chat is gone after a cancelled swipe")
        if isRunning { stopButton.tap() }
        _ = waitIdle(60)
        checkMatchesServer(chat, "back swipe cancelled mid-stream")
    }

    func testBackSwipeCancelledIdleKeyboardUp() throws {
        let chat = startOnFixture("back-cancel-idle")
        typeDraft(marker("kb"))  // keyboard up, nothing sent
        pause(1)
        let barBefore = navBarPNG()
        guard let before = tree() else { return XCTFail("no tree") }
        let frames = headerFrames(before)
        edgeSwipe(to: 0.2, hold: 0.6)
        pause(1.5)
        // On CI the swipe sometimes completes the pop instead of cancelling it: the CI run's finding screenshot is the Chats list,
        // so the header was compared with the list's. Every cancelled-swipe scenario does this there (the mid-stream and landscape
        // ones always) and none on a Mac; the likely cause is the drag reaching the gesture as a jump plus a stationary hold on a
        // stalling runner, which reads as a fling (not verified). The lab could not drive the gesture: an ERROR, as in
        // `testBackSwipeCancelledMidStream`, not a finding about the header.
        XCTAssertTrue(tree()?.exists("chat.transcript") == true, "the chat is gone after a cancelled swipe: the swipe completed the pop")
        checkLayout("after a cancelled back swipe, keyboard up")
        checkKeyboard("after a cancelled back swipe")
        if let after = tree() { compareHeader(frames, headerFrames(after), "cancelled back swipe, keyboard up") }
        if let change = barChange(from: barBefore, to: navBarPNG(), name: "bar") { finding("header", "the navigation bar's pixels differ after a cancelled back swipe (keyboard up): \(change)") }
        _ = chat
    }

    func testOpenChatDuringRunningTurn() throws {
        let chat = fixtureChat("open-during-turn", send: "short hello")
        start()
        pause(1)
        let beforeSend = Date()
        // `hold`: a turn that runs until it is stopped (the end of this scenario), so it outlives the head start and the opening
        // below on any runner. A `drip` turn is over after 24 s and a `slow` one is a finite stream too: on CI the second one was
        // answered and over under the reader (the CI run's screenshot shows the finished reply and no Stop).
        UXHost.client("send", chat.storedID, marker("otherdevice hold"))
        // The server stamps the turn when it takes the message (`prompt.submit`), which is after this call began (the client
        // process starts, connects and resumes the chat first, seconds on a loaded runner) and before it returned. The turn is
        // therefore at least `afterSend` old and at most `beforeSend` old, whatever the load.
        let afterSend = Date()
        // The turn has been running for a while when the phone opens the chat: a clock that restarted at the opening would
        // count from here on and fall behind by this head start, whatever the opening itself takes.
        pause(Self.turnHeadStart)
        open(chat)
        shot("opened-mid-turn")
        XCTAssertTrue(waitRunning(15), "the chat opened mid-turn does not show the running turn (no Stop)")
        pause(1)
        // One clock: the header's m:ss counts from the turn's start on the server, not from the moment of opening.
        let readAt = Date()
        if let shown = headerTimerSeconds().map(Double.init) {
            let atLeast = readAt.timeIntervalSince(afterSend)
            let atMost = Date().timeIntervalSince(beforeSend)
            note("header counts \(Int(shown)) s; the turn was \(Int(atLeast))-\(Int(atMost)) s old when it was read")
            // The label ticks once a second and is read from a snapshot that takes a moment: a few seconds of slack, far less than
            // the head start a restarted clock would be missing.
            if shown < atLeast - Self.clockSlack { finding("timer", "the header counts \(Int(shown)) s though the turn is at least \(Int(atLeast)) s old (the other device's message was accepted that long ago): the clock restarted when the chat opened") }
            if shown > atMost + Self.clockSlack { finding("timer", "the header counts \(Int(shown)) s though the turn is at most \(Int(atMost)) s old (the other device sent that long ago)") }
        } else {
            finding("header", "no working timer in the header of a chat opened mid-turn: \(tree()?.first("chat.header.state")?.label ?? "no state line")")
        }
        checkChatScreen("opened mid-turn")
        stopButton.tap()
        verifySettled(chat, "opened mid-turn, stopped")
    }

    /// How long the other device's turn runs before the phone opens the chat, and the slack the header's clock is allowed
    /// against the lab's own (its label ticks once a second and the snapshot it is read from takes a moment).
    private static let turnHeadStart: TimeInterval = 10
    private static let clockSlack: Double = 4

    func testDeepLinkToDeletedChat() throws {
        let chat = fixtureChat("deeplink-deleted", send: "short hello")
        start()
        open(chat)
        goBack()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 10))
        UXHost.client("delete", chat.storedID)
        pause(1)
        openLink("hermes://chat?session=\(chat.storedID)&profile=default")
        pause(4)
        shot("after-deleted-link")
        checkAlive("link to a deleted chat")
        checkResponsive("link to a deleted chat")
        // Whatever the app shows (a gone page, the list, an error), it is not a spinner that never ends, and Back works.
        if let tree = tree(), tree.exists("chat.loading") { finding("stale", "the deleted chat's page is still loading after 4 s") }
        if tree()?.exists("chat.transcript") == true {
            let msgs = tree()?.userBubbles.count ?? 0
            note("a deleted chat opened its transcript with \(msgs) user bubbles")
        }
        popToRoot("chats.list")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 10), "no way back to the list after a link to a deleted chat")
        checkAlive("back from the deleted chat's link")
        if app.buttons["chat.row.\(chat.storedID)"].exists { finding("stale", "the deleted chat is still listed") }
    }

    func testDeepLinkToOpenChatAndOtherChat() throws {
        let a = fixtureChat("link-a", send: "short hello")
        let b = fixtureChat("link-b", send: "short hello")
        start()
        open(a)
        openLink("hermes://chat?session=\(b.storedID)&profile=default")
        pause(3)
        shot("after-link-b")
        checkChatScreen("link to another chat from a chat")
        let title = tree()?.first("chat.title")?.label ?? ""
        if !title.contains(b.title) { finding("deep-link", "a link to chat B left the screen on '\(title)' instead of '\(b.title)'") }
        // Back must lead somewhere sane (the list), not through a stack of copies of A.
        goBack()
        pause(1)
        let onList = element("chats.list").exists
        let backAgain = !onList && app.buttons["BackButton"].exists
        if backAgain { finding("navigation", "after the link, Back does not reach the list in one step (the stack kept A under B)") }
    }

    func testSheetOverSheet() throws {
        let chat = startOnFixture("sheet-over-sheet")
        // Tap two sheet openers back to back: the second lands while the first is presenting.
        app.buttons["composer.model"].tap()
        let context = app.buttons["chat.context"]
        if context.exists, context.isHittable { context.tap() }
        pause(1.5)
        shot("two-sheets")
        let sheets = ["model.picker", "context.sheet"].filter { tree()?.exists($0) == true }
        note("sheets on screen after the back-to-back taps: \(sheets)")
        checkChatScreen("sheets stacked")
        for _ in 0..<4 where !(element("chat.transcript").isHittable) { closeSheet() }
        pause(0.8)
        // One at a time through the menu: artifacts, then context, then the model picker.
        tap(element("chat.menu"), "the chat menu")
        let artifacts = app.buttons["chat.menu.artifacts"].firstMatch
        if artifacts.waitForExistence(timeout: 4) { artifacts.tap(); pause(1.5); shot("artifacts"); closeSheet() } else { tapAway() }
        if app.buttons["chat.context"].waitForExistence(timeout: 4) { app.buttons["chat.context"].tap(); pause(1.5); shot("context"); closeSheet() }
        checkChatScreen("after the sheets")
        XCTAssertTrue(element("chat.transcript").isHittable, "the transcript is not usable after the sheets closed")
        _ = chat
    }

    func testSwitchModelMidTurn() throws {
        let chat = startOnFixture("model-mid-turn")
        sendAndWait(marker("modelswitch drip"))
        app.buttons["composer.model"].tap()
        XCTAssertTrue(element("model.picker").waitForExistence(timeout: 8), "the model picker did not open")
        shot("picker-mid-turn")
        let fast = element("model.fast")
        if fast.exists { fast.tap(); pause(0.5) }
        let rows = app.elements(withIdentifierPrefix: "model.row.").allElementsBoundByIndex.filter { $0.isHittable }
        if rows.count > 1 { rows[1].tap(); pause(1) }
        if app.buttons["model.done"].exists { app.buttons["model.done"].tap() } else { closeSheet() }
        pause(1.5)
        checkChatScreen("after switching the model mid-turn")
        if isRunning { stopButton.tap() }
        verifySettled(chat, "model switched mid-turn")
    }

    // MARK: Header comparison

    struct HeaderFrames {
        var title: CGRect?
        var context: CGRect?
        var menu: CGRect?
        var back: CGRect?
        var children: [CGRect]
    }

    func headerFrames(_ tree: UXTree) -> HeaderFrames {
        let title = tree.first("chat.title")
        let kids = title.map { t in tree.nodes.filter { $0.depth > t.depth && $0.frame.intersects(t.frame) && $0.type == .staticText }.map(\.frame) } ?? []
        return HeaderFrames(title: title?.frame, context: tree.first("chat.context")?.frame, menu: tree.first("chat.menu")?.frame, back: tree.first("BackButton")?.frame, children: kids)
    }

    func compareHeader(_ a: HeaderFrames, _ b: HeaderFrames, _ when: String) {
        func moved(_ x: CGRect?, _ y: CGRect?) -> Bool {
            guard let x, let y else { return (x == nil) != (y == nil) }
            return abs(x.minX - y.minX) > 1.5 || abs(x.minY - y.minY) > 1.5 || abs(x.width - y.width) > 1.5 || abs(x.height - y.height) > 1.5
        }
        if moved(a.title, b.title) { finding("header", "\(when): the title view changed from \(a.title.map(fmt) ?? "none") to \(b.title.map(fmt) ?? "none")") }
        if moved(a.context, b.context) { finding("header", "\(when): the context button moved") }
        if moved(a.menu, b.menu) { finding("header", "\(when): the menu button moved") }
        if moved(a.back, b.back) { finding("header", "\(when): the back button moved") }
    }
}
// swiftlint:enable line_length
