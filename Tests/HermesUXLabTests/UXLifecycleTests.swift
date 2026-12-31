// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// The phone does things to the app: rotation, background, kill, appearance, text size, accessibility.
@MainActor
final class UXLifecycleTests: UXCase {
    func testRotations() throws {
        try step("rotateDuringStream") { try rotateDuringStream() }
        try step("rotateWithKeyboardUp") { try rotateWithKeyboardUp() }
        try step("rotateWithSheetOpen") { try rotateWithSheetOpen() }
    }

    func testBackgroundAroundATurn() throws {
        try step("backgroundAndForegroundMidStream") { try backgroundAndForegroundMidStream() }
        try step("backgroundRightAfterSend") { try backgroundRightAfterSend() }
    }

    func testKillAndRelaunch() throws {
        try step("killAndRelaunchMidTurn") { try killAndRelaunchMidTurn() }
        try step("killRightAfterSend") { try killRightAfterSend() }
    }

    func testChatScreenAccessibilityAndAppearance() throws {
        try step("accessibilityLabelsOfChatScreen") { try accessibilityLabelsOfChatScreen() }
        try step("darkLightSwitchMidChat") { try darkLightSwitchMidChat() }
    }

    private func rotateDuringStream() throws {
        let chat = startOnFixture("rotate-stream")
        sendAndWait(marker("rot endless"))
        for turn in 0..<3 {
            rotate(landscape: true)
            checkChatScreen("landscape \(turn) while streaming")
            shot("landscape-\(turn)")
            rotate(landscape: false)
            checkChatScreen("portrait \(turn) while streaming")
        }
        if isRunning { stopButton.tap() }
        verifySettled(chat, "rotated during a stream")
    }

    private func rotateWithKeyboardUp() throws {
        _ = startOnFixture("rotate-keyboard")
        typeDraft(marker("kbrot"))
        pause(1)
        checkKeyboard("keyboard up, portrait")
        rotate(landscape: true)
        pause(1)
        shot("landscape-keyboard")
        checkChatScreen("keyboard up, landscape")
        checkKeyboard("keyboard up, landscape")
        if tree()?.exists("composer.text") != true { finding("keyboard", "the composer field is not on screen in landscape with the keyboard up") }
        rotate(landscape: false)
        checkKeyboard("keyboard up, back to portrait")
        checkChatScreen("keyboard up, back to portrait")
    }

    private func rotateWithSheetOpen() throws {
        _ = startOnFixture("rotate-sheet")
        tap(app.buttons["chat.context"], "the context gauge")
        XCTAssertTrue(element("context.sheet").appears(8), "the context sheet did not open")
        rotate(landscape: true)
        shot("landscape-sheet")
        checkAlive("sheet in landscape")
        let done = app.buttons["Done"].firstMatch
        if !(done.exists && done.isHittable) { finding("sheet", "no reachable Done button on the context sheet in landscape") }
        closeSheet()
        rotate(landscape: false)
        checkChatScreen("after the sheet closed in portrait")
    }

    private func backgroundAndForegroundMidStream() throws {
        let chat = startOnFixture("background-stream")
        sendAndWait(marker("bg drip"))
        pause(2)
        goHome()
        pause(5)  // the turn goes on on the server meanwhile
        foreground()
        checkChatScreen("foreground after the stream went on")
        verifySettled(chat, "back from the background mid-stream", timeout: 90)
    }

    private func backgroundRightAfterSend() throws {
        let chat = startOnFixture("background-send")
        let text = marker("bgsend drip")
        typeDraft(text)
        tapSendNow()
        goHome()
        pause(4)
        foreground()
        checkChatScreen("foreground after a send that was backgrounded")
        verifySettled(chat, "background right after send", unique: [text], timeout: 90)
        let sent = serverHistory(chat).filter { $0.role == "user" && $0.text.contains(text) }
        if sent.count != 1 { finding("data-loss", "the message sent just before backgrounding is stored \(sent.count) times") }
    }

    private func killAndRelaunchMidTurn() throws {
        let chat = startOnFixture("kill-relaunch")
        sendAndWait(marker("kill drip"))
        pause(3)
        app.terminate()
        pause(2)
        start(reset: false)
        XCTAssertTrue(element("chats.list").appears(30), "the list did not come back after the relaunch")
        checkFirstPaint(["chat.transcript", "composer.text", "chat.title"], when: "opening the chat after a relaunch", over: 2.0) { open(chat) }
        shot("reopened")
        checkChatScreen("reopened after kill")
        // The turn went on on the server: the app either shows it running or already finished, never stuck on either.
        if isRunning { stopButton.tap() }
        verifySettled(chat, "kill mid-turn then relaunch")
    }

    private func killRightAfterSend() throws {
        let chat = startOnFixture("kill-send")
        let text = marker("killsend short")
        typeDraft(text)
        tapSendNow()
        app.terminate()
        pause(2)
        start(reset: false)
        XCTAssertTrue(element("chats.list").appears(30))
        open(chat)
        checkChatScreen("reopened after kill right after send")
        let rows = serverHistory(chat).filter { $0.role == "user" && $0.text.contains(text) }
        let shown = shownUserTexts.filter { $0.contains(text) }.count
        note("stored \(rows.count), shown \(shown)")
        if rows.count > 1 || shown > 1 { finding("duplicate", "the message sent just before the kill is stored \(rows.count) times and shown \(shown) times") }
        if rows.isEmpty && shown > 0 { finding("data-loss", "the app shows a message the server never stored (a phantom row after the kill)") }
        verifySettled(chat, "kill right after send")
    }

    private func darkLightSwitchMidChat() throws {
        let chat = startOnFixture("dark-light", send: "tool please")
        sendAndWait(marker("theme endless"))
        simDirty = true
        UXHost.sim("ui", "$UDID", "appearance", "dark")
        pause(2)
        shot("dark")
        checkChatScreen("dark while streaming")
        UXHost.sim("ui", "$UDID", "appearance", "light")
        pause(2)
        checkChatScreen("light again while streaming")
        if isRunning { stopButton.tap() }
        verifySettled(chat, "appearance switched mid-chat")
    }

    func testDynamicTypeLargestAndSmallest() throws {
        let chat = fixtureChat("dynamic-type", send: "tool please")
        simDirty = true
        for (index, size) in ["accessibility-extra-extra-extra-large", "extra-small"].enumerated() {
            if index > 0 { app.terminate() }
            UXHost.sim("ui", "$UDID", "content_size", size)
            pause(1)
            start()
            open(chat)
            shot("chat-\(size)")
            checkChatScreen("text size \(size)")
            typeDraft(marker("dt"))
            checkKeyboard("text size \(size)")
            checkLayout("text size \(size), keyboard up")
            shot("chat-\(size)-keyboard")
            dragKeyboardAway()
            checkA11yTargets("text size \(size)")
            // The list and the header must hold too.
            goBack()
            XCTAssertTrue(element("chats.list").appears(10))
            shot("list-\(size)")
            checkAlive("list at \(size)")
        }
    }

    func testReduceMotionStreaming() throws {
        let chat = fixtureChat("reduce-motion", send: "short hello")
        simDirty = true
        let write = UXHost.sim("spawn", "$UDID", "defaults", "write", "com.apple.Accessibility", "ReduceMotionEnabled", "-bool", "true")
        note("Reduce Motion written to the simulator's defaults (ok=\(write.ok)); the app's own reading of it is not observable from here")
        start()
        open(chat)
        sendAndWait(marker("rm endless"))
        pause(3)
        checkChatScreen("streaming with Reduce Motion")
        if isRunning { stopButton.tap() }
        verifySettled(chat, "reduce motion")
        UXHost.sim("spawn", "$UDID", "defaults", "write", "com.apple.Accessibility", "ReduceMotionEnabled", "-bool", "false")
    }

    private func accessibilityLabelsOfChatScreen() throws {
        _ = startOnFixture("voiceover", send: "tool please")
        checkA11yTargets("chat screen")
        // Traversal order: header, then the transcript top to bottom, then the composer.
        guard let tree = tree() else { return XCTFail("no tree") }
        let order = ["BackButton", "chat.title", "chat.context", "chat.menu", "chat.transcript", "composer.text"]
        let ys = order.compactMap { id in tree.first(id).map { (id, $0.frame.minY) } }
        note("traversal anchors by y: " + ys.map { "\($0.0)@\(Int($0.1))" }.joined(separator: " "))
        for id in ["composer.text", "composer.attach", "composer.model", "chat.menu", "chat.context", "chat.title"] {
            if let node = tree.first(id), node.label.isEmpty, node.value.isEmpty { finding("a11y", "\(id) has no accessibility label") }
        }
        for row in tree.userBubbles where row.text.isEmpty { finding("a11y", "a user bubble in \(row.row) has no readable text") }
    }

    func testColdLaunchFirstPaintOfChatList() throws {
        let chat = fixtureChat("cold-launch", send: "short hello")
        start()  // signs in and caches
        open(chat)
        pause(3)
        app.terminate()
        pause(1)
        checkFirstPaint(["chats.list"], when: "cold launch from the caches", over: 2.5) { start(reset: false) }
        checkChatScreen("cold launch")
        let ids = ["chat.row.\(chat.storedID)"]
        checkFirstPaint(ids + ["chat.transcript", "chat.title", "composer.text"], when: "opening a cached chat", over: 2.5) { open(chat) }
    }
}
// swiftlint:enable line_length
