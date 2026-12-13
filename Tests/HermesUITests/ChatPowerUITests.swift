import XCTest

/// The chat's power features against the throwaway mutation dashboard (real turns): sending while a turn runs, the local
/// queue, regenerate, edit & resend, undo, compress, branch, the context meter and slash / `@` autocomplete.
///
/// The busy-turn tests park the turn on an approval request (`approvals.mode: manual`, like `ApprovalFlowUITests`): a
/// turn that waits for an answer is "running" for as long as the test needs, whatever the model's speed.
@MainActor
class ChatPowerUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }
    override nonisolated class var needsManualApprovals: Bool { true }
    override nonisolated class var screenPrefix: String { "chatpower-ui" }

    private static let dangerousPrompt =
        "Use the terminal tool to run exactly this command and nothing else: chmod -R 777 /tmp/hermes-approve-probe-dir"

    // MARK: Helpers

    private var composer: XCUIElement { app.element("composer.text") }

    /// The composer's text. The field is a `UITextView` (`ComposerTextView`): its value is the text itself and empty when there is none (the
    /// placeholder is a separate, accessibility-hidden label).
    private var draft: String {
        composer.value as? String ?? ""
    }

    private func type(_ text: String) {
        composer.tap()
        composer.typeText(text)
    }

    private func clearDraft() {
        composer.tap()
        for _ in 0..<draft.count { composer.typeText(XCUIKeyboardKey.delete.rawValue) }
    }

    /// Types `text` and taps the send button.
    private func send(_ text: String) {
        type(text)
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "typing swaps the idle button for send")
        send.tap()
    }

    /// The composer is idle again: the turn ended.
    private func waitUntilIdle(timeout: TimeInterval = 120, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.buttons["composer.dictate"].waitForExistence(timeout: timeout), "the turn should finish", file: file, line: line)
    }

    private var userMessages: XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "chat.message.user")
    }

    private var hasNoUserMessages: Bool {
        // swiftlint:disable:next empty_count - XCUIElementQuery has no isEmpty
        userMessages.count == 0
    }

    private var assistantMessages: XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "chat.message.assistant")
    }

    private func hasUserMessage(containing text: String) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch.exists
    }

    private func openChatMenu(_ item: String) {
        let menu = app.element("chat.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "the chat menu")
        menu.tap()
        let entry = app.buttons[item]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "\(item) in the chat menu")
        entry.tap()
    }

    private func confirm(file: StaticString = #filePath, line: UInt = #line) {
        let button = app.element("chat.confirm")
        XCTAssertTrue(button.waitForExistence(timeout: 5), "a confirmation", file: file, line: line)
        button.tap()
    }

    /// Starts a chat whose turn waits for an approval; returns once the card is up.
    private func startParkedTurn() {
        startChat(sending: Self.dangerousPrompt)
        XCTAssertTrue(app.element("chat.approval").waitForExistence(timeout: 120), "the turn parks on an approval card")
    }

    // MARK: Busy turn: Add to Queue (Send's long press), queue strip, send now

    /// Queues the draft through the "Add to Queue" item of Send's long-press menu.
    private func addToQueue(file: StaticString = #filePath, line: UInt = #line) {
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), "Send with the draft", file: file, line: line)
        send.press(forDuration: 1.0)
        let item = app.buttons["composer.addToQueue"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "a long press on Send offers Add to Queue", file: file, line: line)
        item.tap()
    }

    func testAddToQueueMenuQueuesLocallyWithEditDeleteAndDrainsAfterTheTurn() throws {
        try launchOnTestServer()
        XCTAssertFalse(app.buttons["composer.addToQueue"].exists, "no queue item while idle")
        startParkedTurn()

        XCTAssertTrue(app.buttons["composer.stop"].waitForExistence(timeout: 10), "the primary button is Stop while the field is empty")
        XCTAssertFalse(app.buttons["composer.addToQueue"].exists, "nothing to queue yet")
        shot("queue-menu-empty")

        type("queued alpha")
        XCTAssertTrue(app.buttons["composer.send"].exists, "the primary button is Send while there is text")
        XCTAssertTrue(app.buttons["composer.stop"].exists, "a draft leaves Stop in its slot beside Send")
        shot("queue-menu-draft")
        addToQueue()
        XCTAssertTrue(app.element("composer.queue").waitForExistence(timeout: 10), "the message waits in the queue strip")
        XCTAssertTrue(app.staticTexts["1 Queued"].exists)
        XCTAssertEqual(draft, "")

        // The turn is parked on an approval, so Send queues too (a steer would sit behind it).
        send("queued beta")
        XCTAssertTrue(app.staticTexts["2 Queued"].waitForExistence(timeout: 5))
        shot("queue-two")

        // Edit takes the last one back into the composer; the button puts it back.
        app.buttons.matching(identifier: "composer.queue.edit").element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["1 Queued"].waitForExistence(timeout: 5))
        XCTAssertEqual(draft, "queued beta")
        addToQueue()
        XCTAssertTrue(app.staticTexts["2 Queued"].waitForExistence(timeout: 5))
        XCTAssertEqual(draft, "")

        // Delete the second one.
        app.buttons.matching(identifier: "composer.queue.delete").element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["1 Queued"].waitForExistence(timeout: 5))

        // The turn ends: the queued message is sent on its own (never earlier).
        XCTAssertEqual(userMessages.count, 1, "nothing queued has been sent yet")
        app.buttons["approval.deny"].tap()
        let alpha = app.staticTexts.matching(NSPredicate(format: "label == 'queued alpha'")).firstMatch
        XCTAssertTrue(alpha.waitForExistence(timeout: 120), "the queued message is sent after the turn")
        XCTAssertTrue(app.element("composer.queue").waitForNonExistence(timeout: 10), "and leaves the queue")
        waitUntilIdle()
        XCTAssertFalse(app.buttons["composer.addToQueue"].exists, "the menu goes with the turn")
        XCTAssertFalse(hasUserMessage(containing: "queued beta"), "a deleted message is never sent")
    }

    func testSendNowSteersTheRunningTurnWithTheQueuedMessage() throws {
        try launchOnTestServer()
        startParkedTurn()

        type("go another way")
        addToQueue()
        XCTAssertTrue(app.element("composer.queue").waitForExistence(timeout: 10))
        app.buttons["composer.queue.sendNow"].tap()

        XCTAssertTrue(
            app.element("chat.delivery.steering").waitForExistence(timeout: 30),
            "the message waits in the running turn and its row says steering (the parked turn cannot take it in)"
        )
        XCTAssertTrue(app.element("composer.queue").waitForNonExistence(timeout: 10))
        shot("steered-now")
        if app.buttons["approval.deny"].exists { app.buttons["approval.deny"].tap() }
        waitUntilIdle()
    }

    func testSettingsChoosesWhatSendDoesWhileHermesIsWorking() throws {
        try launchOnTestServer()
        app.selectTab("settings")
        let picker = app.buttons["settings.busySend"]
        for _ in 0..<3 where !picker.exists { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "Settings → Chat offers the preference")
        XCTAssertTrue(picker.label.contains("Delivers now") || (picker.value as? String) == "Delivers now", "it defaults to delivering now")
        picker.tap()
        let queue = app.buttons["Adds to queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        shot("busy-send-setting")
        queue.tap()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 5) { picker.label.contains("Adds to queue") || (picker.value as? String) == "Adds to queue" },
            "the choice shows on the row"
        )

        // The preference outlives the launch (it is not app state the flows reset): put the default back.
        picker.tap()
        let deliver = app.buttons["Delivers now"]
        XCTAssertTrue(deliver.waitForExistence(timeout: 5))
        deliver.tap()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 5) { picker.label.contains("Delivers now") || (picker.value as? String) == "Delivers now" },
            "and the default shows again"
        )
    }

    // MARK: Regenerate, edit, undo, compress, branch, context

    func testRegenerateAndEditResend() throws {
        try launchOnTestServer()
        startChat(sending: "Reply with exactly: one")
        waitUntilIdle()
        send("Reply with exactly: two")
        waitUntilIdle()
        XCTAssertEqual(userMessages.count, 2)

        // Regenerate the last reply from the turn row under it: the turn runs again, nothing is duplicated.
        let regenerate = app.buttons["chat.turn.regenerate"]
        XCTAssertTrue(regenerate.waitForExistence(timeout: 5), "the newest reply offers Regenerate in its turn row")
        shot("turn-actions")
        regenerate.tap()
        waitUntilIdle()
        XCTAssertEqual(userMessages.count, 2, "regenerate replaces the turn")
        XCTAssertEqual(assistantMessages.count, 2)

        // Edit & Resend: a tap on the message does nothing; a long press lifts the bubble over its menu. The banner,
        // cancel, then the real edit with the older-turns confirmation.
        let edit = app.buttons["Edit & Resend"]
        let bubble = userMessages.element(boundBy: 0).staticTexts.firstMatch
        bubble.tap()
        XCTAssertFalse(edit.waitForExistence(timeout: 1.5), "a tap on the user's message shows no actions")
        func openEdit() {
            bubble.press(forDuration: 1.0)
            XCTAssertTrue(edit.waitForExistence(timeout: 5), "a held user message offers Edit & Resend")
            XCTAssertTrue(app.buttons["Copy"].exists)
            XCTAssertTrue(app.buttons["Share"].exists)
            XCTAssertFalse(app.buttons["Retry"].exists, "a delivered message has no Retry")
            shot("own-message-menu")
            edit.tap()
        }
        openEdit()
        XCTAssertTrue(app.element("composer.edit").waitForExistence(timeout: 5), "the Editing message banner")
        XCTAssertTrue(draft.hasPrefix("Reply with exactly: one"))
        shot("editing")
        app.buttons["composer.edit.cancel"].tap()
        XCTAssertTrue(app.element("composer.edit").waitForNonExistence(timeout: 5))
        XCTAssertEqual(draft, "")

        openEdit()
        XCTAssertTrue(app.element("composer.edit").waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText(" please")
        app.buttons["composer.send"].tap()
        let sheet = app.element("chat.confirm")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "an edit that drops later turns asks first")
        shot("edit-confirm")
        // Dismissing it sends nothing and gives the edit back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.element("composer.edit").waitForExistence(timeout: 5), "dismissing the confirmation keeps the edit")
        XCTAssertTrue(draft.hasSuffix(" please"))
        XCTAssertEqual(userMessages.count, 2)
        app.buttons["composer.send"].tap()
        confirm()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 60) { self.userMessages.count == 1 },
            "the edited message replaces itself and the later turn"
        )
        waitUntilIdle()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'please'")).firstMatch.exists)
    }

    func testUndoContextCompressAndBranch() throws {
        try launchOnTestServer()
        startChat(sending: "Reply with exactly: one")
        waitUntilIdle()
        send("Reply with exactly: three")
        waitUntilIdle()
        XCTAssertEqual(userMessages.count, 2)

        // The header menu is short: Compress and Branch are not in it (the context sheet and the newest reply hold them),
        // and the chat's own housekeeping is one submenu.
        app.element("chat.menu").tap()
        XCTAssertTrue(app.buttons["chat.menu.artifacts"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["chat.menu.undo"].exists)
        XCTAssertFalse(app.buttons["chat.menu.compress"].exists)
        XCTAssertFalse(app.buttons["chat.menu.branch"].exists)
        shot("header-menu")
        let chatSubmenu = app.buttons["chat.menu.chat"]
        XCTAssertTrue(chatSubmenu.exists, "rename, pin, move and delete sit in the Chat submenu")
        chatSubmenu.tap()
        // The system drops the identifiers of a submenu's rows: they are found by their names.
        XCTAssertTrue(app.buttons["Rename…"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Pin"].exists || app.buttons["Unpin"].exists)
        XCTAssertTrue(app.buttons["Delete"].exists)
        shot("header-menu-chat")
        // A tap outside closes the menu; Undo is a row of its own.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.45)).tap()
        XCTAssertTrue(app.buttons["Rename…"].waitForNonExistence(timeout: 5))
        openChatMenu("chat.menu.undo")
        confirm()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 30) { self.userMessages.count == 1 }, "undo removes the last turn")
        XCTAssertEqual(draft, "Reply with exactly: three", "and puts its text back in the composer")
        shot("after-undo")

        // The context meter and its sheet.
        let gauge = app.element("chat.context")
        XCTAssertTrue(gauge.waitForExistence(timeout: 30), "the toolbar gauge")
        gauge.tap()
        XCTAssertTrue(app.element("context.sheet").waitForExistence(timeout: 10), "Context Usage")
        XCTAssertTrue(app.element("context.meter").exists)
        shot("context-sheet")

        // Compress is in the sheet: it asks first, then runs.
        let compress = app.buttons["context.compress"]
        XCTAssertTrue(compress.waitForExistence(timeout: 5), "Compress Context is in the context sheet")
        compress.tap()
        confirm()
        XCTAssertTrue(app.element("chat.menu").waitForExistence(timeout: 120))
        XCTAssertEqual(userMessages.count, 1, "a compression that changed nothing leaves the chat as it was")

        // Branch (under the newest reply) opens a new chat on top with the same history.
        let title = app.element("chat.title").label
        let branch = app.buttons["chat.turn.branch"]
        XCTAssertTrue(branch.waitForExistence(timeout: 10), "the newest reply offers Branch")
        branch.tap()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 30) { app.element("chat.title").exists && app.element("chat.title").label != title },
            "the branch opens as a new chat"
        )
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 30) { self.userMessages.count == 1 }, "it carries the history")
        shot("branch")

        // The branch is marked as a fork; the banner opens the chat it came from.
        let fork = app.buttons["chat.fork"]
        XCTAssertTrue(fork.waitForExistence(timeout: 10), "a branched chat names its parent")
        XCTAssertTrue(fork.label.hasPrefix("Forked from"))
        shot("fork-banner")
        fork.tap()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 30) { app.element("chat.title").exists && app.element("chat.title").label == title },
            "the banner opens the parent chat"
        )
        XCTAssertFalse(app.buttons["chat.fork"].exists, "the parent is not a fork itself")
    }

    // MARK: Slash and @ autocomplete, typed commands

    func testSlashAutocompleteFiltersCompletesArgumentsAndRunsTypedCommands() throws {
        try launchOnTestServer()
        startChat(sending: "Reply with exactly: pong")
        waitUntilIdle()

        type("/")
        let list = app.element("composer.suggestions")
        XCTAssertTrue(list.waitForExistence(timeout: 15), "typing / lists the commands")
        XCTAssertTrue(app.element("composer.suggestion./new").exists)
        shot("slash-list")

        composer.typeText("re")
        XCTAssertTrue(app.element("composer.suggestion./retry").waitForExistence(timeout: 5), "the list filters as you type")
        XCTAssertFalse(app.element("composer.suggestion./new").exists)
        shot("slash-filtered")
        app.element("composer.suggestion./reasoning").tap()
        XCTAssertTrue(draft.hasPrefix("/reasoning "), "picking a command that takes an argument leaves the caret after a space")
        XCTAssertTrue(app.element("composer.suggestion.high").waitForExistence(timeout: 10), "the argument stage offers the levels")
        shot("slash-arguments")
        app.element("composer.suggestion.high").tap()
        XCTAssertEqual(draft.trimmingCharacters(in: .whitespaces), "/reasoning high")

        // `@` references.
        clearDraft()
        composer.typeText("look at @")
        XCTAssertTrue(app.element("composer.suggestions").waitForExistence(timeout: 15), "typing @ lists the references")
        shot("at-list")
        clearDraft()
        XCTAssertTrue(app.element("composer.suggestions").waitForNonExistence(timeout: 5), "no trigger, no list")

        // Typed commands: /help shows the list, a server command's answer opens in a sheet.
        send("/help")
        XCTAssertTrue(app.element("composer.suggestions").waitForExistence(timeout: 10), "/help opens the command list")
        clearDraft()
        send("/usage")
        XCTAssertTrue(app.element("command.output").waitForExistence(timeout: 15), "a server command's answer opens in a sheet")
        shot("command-output")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.element("command.output").waitForNonExistence(timeout: 5))
        XCTAssertEqual(draft, "", "the command line is consumed")
        XCTAssertEqual(userMessages.count, 1, "a command is not a message")

        // Titles are unique on the server: the name carries the run's time.
        let newTitle = "Autocomplete \(Int(Date().timeIntervalSince1970))"
        send("/title \(newTitle)")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 30) { self.app.element("chat.title").label.contains(newTitle) },
            "/title renames the chat"
        )

        send("/undo")
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 30) { self.hasNoUserMessages }, "/undo drops the last turn")
        XCTAssertEqual(draft, "Reply with exactly: pong", "and puts its text back")

        clearDraft()
        send("/new")
        let fresh = app.element("composer.text")
        _ = fresh.waitForExistence(timeout: 5)
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        shot("after-new-send")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 30) {
                self.hasNoUserMessages && fresh.exists && self.app.element("chat.title").label.hasPrefix("New chat")
            },
            "/new opens a new chat"
        )
        shot("after-new")
    }
}
