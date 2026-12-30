import XCTest

/// A long reply, the chat's sheets and menus, the composer with its lists, tool rows.
@MainActor
final class ChatAuditTests: AuditCase {
    func testChatLong() throws {
        expect("chat-long-end", "chat-long-scrolled", "chat-long-top")
        launch()
        openChat("long answer")
        let transcript = element("chat.transcript")
        inBothOrientations {
            jumpToEnd()
            // On the small phone on its side the ↓ button's tap left the reader at the top (a finding for the app, the same in
            // every audit so far): the end is reached by drags, so the shot is the end whatever the button did.
            scrollToEnd()
            snap("chat-long-end")
            // The answer is only a screen and a half long: a full drag from the end already reaches the top (the "scrolled"
            // and "top" shots were byte-identical). The first drag is a short one, the second goes all the way.
            let from = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            from.press(forDuration: 0.05, thenDragTo: transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)),
                       withVelocity: .slow, thenHoldForDuration: 0.1)
            pause(1.0)
            snap("chat-long-scrolled")
            for _ in 0..<3 { scroll(up: false, in: transcript) }
            pause(1.0)
            snap("chat-long-top")
        }
    }

    /// Rotating while scrolled up and then tapping the ↓ button used to leave the whole column 62 pt left of its place
    /// (the scroll animated to x = 0 instead of -(left safe inset)). The row's left edge must not move with the jump.
    func testRotateThenJumpToEnd() throws {
        expect("chat-rotate-jump")
        launch()
        openChat("long answer")
        rotate(landscape: false)
        jumpToEnd()
        let transcript = element("chat.transcript")
        for _ in 0..<3 { scroll(up: false, in: transcript) }
        pause(1.0)
        snap("chat-rotate-jump")
        rotate(landscape: true)
        pause(0.8)
        let rows = {
            self.app.elements(withIdentifierPrefix: "transcript.row.").allElementsBoundByIndex.filter { $0.exists && $0.frame.width > 0 }
        }
        guard let before = rows().map(\.frame.minX).min() else { return XCTFail("no transcript row on screen after the rotation") }
        XCTAssertTrue(element("chat.scrollToBottom").waitForExistence(timeout: 6), "the ↓ button is missing after the rotation")
        tap(element("chat.scrollToBottom"), "the ↓ button")
        pause(1.2)
        XCTAssertTrue(element("chat.turn.actions").waitForExistence(timeout: 4), "the ↓ tap did not bring the end of the reply into view")
        guard let after = rows().map(\.frame.minX).min() else { return XCTFail("no transcript row on screen after the jump") }
        snap("chat-rotate-jump")
        XCTAssertEqual(after, before, accuracy: 1, "the column moved \(before - after) pt sideways with the jump to the end")
        rotate(landscape: false)
    }

    func testChatSheets() throws {
        expect("chat-context-sheet", "chat-menu", "chat-model-picker")
        launch()
        openChat("long answer")
        inBothOrientations {
            // The toolbar's gauge opens the sheet; the menu lists "Context Usage" only while there is no gauge.
            if element("chat.context").waitForExistence(timeout: 4) {
                tap(element("chat.context"), "the context gauge")
            } else {
                chatMenu("context")
            }
            XCTAssertTrue(element("context.sheet").waitForExistence(timeout: 8), "the context sheet did not open")
            snap("chat-context-sheet")
            closeSheet()

            tap(element("chat.menu"), "the chat options button")
            snap("chat-menu")
            tapAway()

            tap(element("composer.model"), "the model pill")
            XCTAssertTrue(element("model.picker").waitForExistence(timeout: 8), "the model picker did not open")
            snap("chat-model-picker")
            closeSheet()
        }
    }

    func testComposer() throws {
        expect("composer-keyboard", "composer-seven-lines", "composer-slash", "composer-at", "composer-keyboard-dragged")
        launch()
        openChat("long answer")
        let composer = element("composer.text")
        inBothOrientations {
            composer.tap()
            pause(1.2)
            snap("composer-keyboard")
            composer.typeText("one\ntwo\nthree\nfour\nfive\nsix\nseven")
            pause(0.8)
            snap("composer-seven-lines")
            if isLandscape, composer.frame.height > 90 {
                defect("the composer field is \(Int(composer.frame.height)) pt tall with seven lines in landscape (two lines is about 56)")
            }
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
            composer.typeText("/")
            pause(1.5)
            snap("composer-slash")
            assertAboveKeyboard(composer, "the composer field with the slash list")
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
            composer.typeText("@")
            pause(1.5)
            snap("composer-at")
            assertAboveKeyboard(composer, "the composer field with the @ list")
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
            dragKeyboardAway()
            snap("composer-keyboard-dragged")
            if app.keyboards.firstMatch.exists { defect("the keyboard did not go with the drag") }
        }
    }

    /// Board states of the composer that no other test shoots: empty, typing, a voice note, the queue strip expanded.
    func testComposerStates() throws {
        expect("composer-empty", "composer-typing", "composer-recording", "composer-queue-strip", "composer-steer-field")
        launch()
        inBothOrientations {
            startNewChat()
            dragKeyboardAway()
            pause(0.5)
            snap("composer-empty")
            let composer = element("composer.text")
            composer.tap()
            composer.typeText("Summarize why this morning's backup run failed and propose a fix")
            pause(0.8)
            snap("composer-typing")
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 70))
            dragKeyboardAway()
            if tapIfPresent(app.buttons["composer.dictate"], timeout: 3) {
                // The microphone prompt is the system's: it is answered here, never shot over the bar.
                let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].firstMatch
                if allow.waitForExistence(timeout: 3) { allow.tap() }
                pause(1.5)
                snap("composer-recording")
                tapIfPresent(app.buttons["composer.record.cancel"], timeout: 2)
                pause(0.6)
            } else {
                defect("the dictate button is missing in the empty composer")
            }
            // A turn that runs: the field says "Steer Hermes", two messages wait in the queue strip.
            // "hold" never ends by itself (the mock streams one chunk and waits), so a loaded machine cannot finish
            // the turn before the queue taps; the guard restarts it if something ended it anyway.
            send("hold the line please")
            XCTAssertTrue(
                element("chat.status").waitForExistence(timeout: 30) || element("chat.message.assistant").waitForExistence(timeout: 30)
            )
            pause(2)
            dragKeyboardAway()
            for text in ["then update the changelog entry", "and open a draft PR against main"] {
                if !app.buttons["composer.stop"].exists {
                    send("hold the line again")
                    XCTAssertTrue(app.buttons["composer.stop"].waitForExistence(timeout: 30), "no running turn to queue behind")
                    dragKeyboardAway()
                }
                composer.tap()
                composer.typeText(text)
                XCTAssertTrue(addToQueueFromSend(), "Add to Queue in Send's long-press menu is missing")
                pause(0.6)
            }
            dragKeyboardAway()
            pause(0.6)
            snap("composer-queue-strip")
            composer.tap()
            pause(0.8)
            snap("composer-steer-field")
            dragKeyboardAway()
            tapIfPresent(app.buttons["composer.stop"], timeout: 2)
            pause(2)
        }
    }

    func testToolRows() throws {
        expect("chat-tool-row", "chat-tool-expanded", "chat-patch-tools")
        launch()
        openChat("tool call")
        inBothOrientations {
            // On its side the window shows only the end of the reply and the tool row is above it, out of reach: the "row" and
            // "expanded" shots were the same picture of the end. Both are taken at the top, where the row is.
            scrollToTop()
            snap("chat-tool-row")
            // Two or more calls fold into one `chat.toolgroup` row: it opens first, then the call's own row. Both are put
            // back so the next pass starts alike.
            let group = element("chat.toolgroup")
            let grouped = tapIfPresent(group)
            tapIfPresent(element("chat.tool"))
            snap("chat-tool-expanded")
            if tapIfPresent(element("chat.tool")), grouped { tapIfPresent(group) }
        }
        openChat("Audit patch")
        inBothOrientations {
            jumpToEnd()
            snap("chat-patch-tools")
        }
    }

    /// A reply that thinks (`reasoning_content`) and then calls a tool: the two rows are one joined card.
    func testReasoningToolsCard() throws {
        expect("reasoning-tools-card", "reasoning-tools-expanded")
        launch()
        startNewChat()
        send("thinkcard please")
        waitForReply(timeout: 90)
        inBothOrientations {
            dragKeyboardAway()
            jumpToEnd()
            snap("reasoning-tools-card")
            let reasoning = element("chat.reasoning.toggle")
            if tapIfPresent(reasoning) {
                snap("reasoning-tools-expanded")
                tapIfPresent(reasoning)
            } else {
                defect("no chat.reasoning row")
            }
        }
    }

    /// The streaming cursor takes no layout space: a block is as tall while it streams as it is with the same text when the reply
    /// is done. Only samples of the finished text count: a sample takes a second and more on a loaded runner, so the last one
    /// before the end is often of a shorter text.
    func testStreamingCursorHeight() throws {
        // Portrait only, so nothing is promised with `expect` (it promises both orientations).
        launch()
        startNewChat()
        send("slow long answer please")
        dragKeyboardAway()
        let blocks = app.descendants(matching: .any).matching(identifier: "chat.message.assistant")
        XCTAssertTrue(blocks.element(boundBy: 0).waitForExistence(timeout: 180))
        // Text and height of the blocks on screen, each read in one snapshot. Not the list bullets: a finished one's
        // accessibility frame is 16 pt larger on each side, while the item's text beside it stays where it was.
        func sample() -> [String: CGFloat] {
            var found: [String: CGFloat] = [:]
            for block in blocks.allElementsBoundByIndex {
                if let shot = try? block.snapshot(), shot.label.count > 1, shot.frame.height > 0 { found[shot.label] = shot.frame.height }
            }
            return found
        }
        var streaming: [String: CGFloat] = [:]
        snap("cursor-streaming")
        let deadline = Date().addingTimeInterval(240)
        while element("composer.stop").exists, Date() < deadline {
            streaming.merge(sample()) { _, newest in newest }
            pause(0.1)
        }
        waitForReply()
        let finished = sample()
        snap("cursor-finished")
        let compared = finished.filter { streaming[$0.key] != nil }
        XCTAssertFalse(compared.isEmpty, "no block was seen with its final text while the reply streamed (\(streaming.count) samples)")
        for (text, height) in compared {
            XCTAssertEqual(streaming[text] ?? 0, height, accuracy: 0.5, "a block changed height when streaming ended: \(text.prefix(60))")
        }
    }

    func testApproval() throws {
        expect("approval-card", "approval-composer-keyboard", "approval-queue")
        launch()
        startNewChat()
        send("approve please")
        XCTAssertTrue(element("chat.approval").waitForExistence(timeout: 60), "the approval card did not appear")
        let composer = element("composer.text")
        inBothOrientations {
            dragKeyboardAway()
            pause(0.6)
            snap("approval-card")
            composer.tap()
            pause(1.0)
            composer.typeText(isLandscape ? "queued beta" : "queued alpha")
            snap("approval-composer-keyboard")
            addToQueueFromSend(timeout: 2)
            composer.typeText("a draft while queued")
            dragKeyboardAway()
            snap("approval-queue")
            // The draft must not carry over: the caret goes to the end of the text, then everything is deleted.
            composer.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            pause(0.6)
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
            dragKeyboardAway()
        }
        tapIfPresent(app.buttons["approval.deny"], timeout: 5)
        waitForReply(timeout: 90)
    }

    /// A plugin's `approve` directive: the card names the tool (no command block) and Allow Once lets it run.
    func testToolApproval() throws {
        expect("toolapproval-card")
        launch()
        startNewChat()
        send("toolapprove please")
        XCTAssertTrue(element("chat.approval").waitForExistence(timeout: 60), "the tool approval card did not appear")
        inBothOrientations {
            dragKeyboardAway()
            pause(0.6)
            snap("toolapproval-card")
        }
        tapIfPresent(app.buttons["approval.once"], timeout: 5)
        waitForReply(timeout: 90)
    }

    func testClarify() throws {
        expect("clarify-card")
        launch()
        startNewChat()
        send("clarify please")
        XCTAssertTrue(element("chat.clarify").waitForExistence(timeout: 60), "the clarify card did not appear")
        inBothOrientations {
            dragKeyboardAway()
            pause(0.6)
            snap("clarify-card")
            checkClarifyHeaderBelowBar()
        }
    }

    /// An open-ended question has a text field: the keyboard comes up for it (the question with choices has no field, so the
    /// keyboard shot of the single test showed no keyboard and equalled the card's).
    func testClarifyTyped() throws {
        expect("clarify-typed-card", "clarify-keyboard")
        launch()
        startNewChat()
        send("clarify typed please")
        XCTAssertTrue(element("chat.clarify").waitForExistence(timeout: 60), "the clarify card did not appear")
        inBothOrientations {
            dragKeyboardAway()
            pause(0.6)
            snap("clarify-typed-card")
            let field = element("chat.clarify").textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "the open-ended question has no text field")
            field.tap()
            pause(1.2)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard did not come up for the clarify field")
            assertAboveKeyboard(field, "the clarify field")
            snap("clarify-keyboard")
            dragKeyboardAway()
        }
    }

    /// The card's header ("Hermes has a question") is on screen below the navigation bar, not under its title.
    private func checkClarifyHeaderBelowBar() {
        let card = element("chat.clarify")
        let bar = app.navigationBars.firstMatch
        guard card.exists, bar.exists else { return defect("no clarify card or navigation bar to compare") }
        if card.frame.minY < bar.frame.maxY - 2 {
            defect("the clarify card starts at \(Int(card.frame.minY)) pt, under the navigation bar that ends at \(Int(bar.frame.maxY)) pt")
        }
    }

    func testBusy() throws {
        expect("busy-streaming-keyboard", "busy-streaming", "busy-steered-keyboard", "busy-queue-keyboard", "busy-queue-popover")
        launch()
        inBothOrientations {
            startNewChat()
            send("slow long answer please")
            let status = element("chat.status")
            let reply = element("chat.message.assistant")
            XCTAssertTrue(status.waitForExistence(timeout: 30) || reply.waitForExistence(timeout: 30), "the turn did not start")
            pause(3)
            snap("busy-streaming-keyboard")
            dragKeyboardAway()
            snap("busy-streaming")
            let composer = element("composer.text")
            composer.tap()
            pause(0.8)
            composer.typeText("steer it now")
            app.buttons["composer.send"].tap()
            pause(1.5)
            snap("busy-steered-keyboard")
            composer.typeText("queue this one")
            XCTAssertTrue(addToQueueFromSend(), "Add to Queue in Send's long-press menu is missing")
            pause(1.0)
            snap("busy-queue-keyboard")
            if tapIfPresent(element("composer.queue.badge"), timeout: 2) {
                pause(0.8)
                snap("busy-queue-popover")
                tapAway()
            } else {
                snap("busy-queue-popover")
            }
            tapIfPresent(app.buttons["composer.stop"], timeout: 2)
            pause(2)
        }
    }

    // MARK: Board states (failed tool, fork banner, error card, message and link actions, goal)

    /// A tool call that fails, then "Branch in new chat" from its reply: the failed row and the fork banner.
    func testFailedToolAndFork() throws {
        expect("board-failed-tool", "board-fork-banner")
        launch()
        startNewChat()
        send("failtool please")
        waitForReply(timeout: 90)
        inBothOrientations {
            dragKeyboardAway()
            tapIfPresent(element("chat.tool"), timeout: 2)
            snap("board-failed-tool")
        }
        tap(element("chat.turn.branch"), "the branch button")
        XCTAssertTrue(element("chat.fork").waitForExistence(timeout: 20), "the branched chat has no fork banner")
        inBothOrientations {
            dragKeyboardAway()
            snap("board-fork-banner")
        }
    }

    /// The provider fails: the turn stops with the error card and its Retry.
    func testErrorCard() throws {
        expect("board-error-card")
        launch()
        startNewChat()
        send("boom please")
        XCTAssertTrue(element("chat.notice.error").waitForExistence(timeout: 150), "the error card did not appear")
        inBothOrientations {
            dragKeyboardAway()
            snap("board-error-card")
        }
    }

    /// Long press on the user's bubble (it lifts over its menu), long press on a link (its menu).
    func testMessageAndLinkActions() throws {
        expect("board-message-actions", "board-link-menu")
        launch()
        openChat("link please")
        inBothOrientations {
            let bubble = app.elements(withIdentifierPrefix: "chat.message.user").firstMatch
            let text = bubble.staticTexts.firstMatch
            var opened = false
            if text.waitForExistence(timeout: 6) {
                text.press(forDuration: 1.0)
                pause(0.6)
                opened = app.buttons["Copy"].waitForExistence(timeout: 4)
            }
            snap("board-message-actions")
            XCTAssertTrue(opened, "the message menu did not open")
            tapAway()
            pause(0.5)
            // "See [the docs](…) and …": the first words of the reply's first line are the link.
            let reply = app.elements(withIdentifierPrefix: "chat.message.assistant").firstMatch
            if reply.waitForExistence(timeout: 4) {
                let link = app.links.firstMatch
                let target = link.exists ? link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    : reply.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.28))
                target.press(forDuration: 1.2)
                pause(0.8)
            }
            snap("board-link-menu")
            tapAway()
        }
    }

    /// Sets a goal from the menu: the goal capsule under the bar, and the menu with the goal set.
    func testGoal() throws {
        expect("board-goal-pill", "board-goal-menu")
        launch()
        openChat("short hello")
        if !element("chat.goal.pill").waitForExistence(timeout: 3) {
            chatMenu("goal")
            let field = element("chat.goal.field")
            XCTAssertTrue(field.waitForExistence(timeout: 6), "the goal sheet has no field")
            field.tap()
            field.typeText("publish the 0.22 post")
            tap(element("chat.goal.set"), "Set Goal")
            pause(2)
            closeSheet()
        }
        inBothOrientations {
            let pill = element("chat.goal.pill").waitForExistence(timeout: 8)
            snap("board-goal-pill")
            XCTAssertTrue(pill, "no goal capsule")
            tap(element("chat.menu"), "the chat options button")
            snap("board-goal-menu")
            tapAway()
        }
    }

    /// The element is wholly above the keyboard (the field the reader types in must not be covered).
    func assertAboveKeyboard(_ element: XCUIElement, _ what: String) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 3), element.exists else {
            return defect("\(what): no keyboard or no field")
        }
        if element.frame.maxY > keyboard.frame.minY + 0.5 {
            defect("\(what) is covered by the keyboard: field \(element.frame) keyboard \(keyboard.frame)")
        }
    }
}

extension ChatAuditTests {
    /// A photo from the simulator's library in the attachment strip, above the typed text.
    func testComposerAttachments() throws {
        expect("composer-attachments")
        launch()
        startNewChat()
        dragKeyboardAway()
        tap(element("composer.attach"), "the attach button")
        tap(app.buttons["Photo Library"], "Photo Library")
        // The picker is out of process: its photos are tapped by position, once its grid is there and laid out.
        let window = app.windows.firstMatch
        _ = element("photos_layout").waitForExistence(timeout: 40)
        pause(3)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46)).tap()
        pause(1.5)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.905, dy: 0.153)).tap()
        XCTAssertTrue(element("composer.attachments").waitForExistence(timeout: 20), "no attachment chip appeared")
        element("composer.text").tap()
        element("composer.text").typeText("What changed between these?")
        pause(1)
        inBothOrientations {
            snap("composer-attachments")
        }
    }

    /// A document attached through the system Files picker: the chip with a type badge and the size (the file is seeded into
    /// "On My iPhone" before the run).
    func testComposerFileAttachment() throws {
        expect("composer-file-attachment")
        launch()
        startNewChat()
        dragKeyboardAway()
        tap(element("composer.attach"), "the attach button")
        tap(app.buttons["Choose File"], "Choose File")
        pause(3)
        let spec = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'spec'")).firstMatch
        if !spec.waitForExistence(timeout: 8) {
            for label in ["On My iPhone", "Browse"] where app.buttons[label].exists || app.staticTexts[label].exists {
                (app.buttons[label].exists ? app.buttons[label] : app.staticTexts[label]).tap()
                pause(1.5)
            }
        }
        XCTAssertTrue(spec.waitForExistence(timeout: 10), "spec.pdf is not in the picker: \(app.debugDescription.prefix(1500))")
        spec.tap()
        pause(1.5)
        // The picker allows several files, so the tap only selects: "Open" (out of process, so by position) attaches it.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.866, dy: 0.1145)).tap()
        XCTAssertTrue(element("composer.attachments").waitForExistence(timeout: 20), "no attachment chip appeared")
        element("composer.text").tap()
        element("composer.text").typeText("What changed between these?")
        pause(1)
        inBothOrientations {
            snap("composer-file-attachment")
        }
    }

    /// Five messages waiting behind a running turn: the queue strip shows three and "+2 more".
    func testQueueOverflow() throws {
        expect("composer-queue-overflow")
        launch()
        startNewChat()
        send("hold the line please")
        XCTAssertTrue(app.buttons["composer.stop"].waitForExistence(timeout: 30), "no running turn to queue behind")
        pause(2)
        dragKeyboardAway()
        let composer = element("composer.text")
        for number in 1...5 {
            composer.tap()
            composer.typeText("queued message number \(number)")
            XCTAssertTrue(addToQueueFromSend(), "Add to Queue in Send's long-press menu is missing")
            pause(0.6)
        }
        dragKeyboardAway()
        pause(0.6)
        inBothOrientations {
            snap("composer-queue-overflow")
        }
        tapIfPresent(app.buttons["composer.stop"], timeout: 2)
    }
}
