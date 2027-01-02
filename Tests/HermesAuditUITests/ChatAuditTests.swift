import XCTest

/// What every audit run checks first (`scripts/landscape-audit.sh`): signed in, the seeded chats listed, one opens with its
/// history from the server, and (with both appearances) the app follows the switch to dark. A run whose smoke check fails
/// stops there.
@MainActor
final class SmokeAuditTests: AuditCase {
    func testSmoke() throws {
        launch()
        if Self.bothAppearances { assertAppearanceSwitches() }
        openChat("Audit long answer")
        XCTAssertTrue(element("chat.message.assistant").waitForExistence(timeout: 30), "the server did not send the chat's history")
    }
}

/// A long reply, the chat's sheets and menus, the composer with its lists, tool rows.
@MainActor
final class ChatAuditTests: AuditCase {
    func testChatLong() throws {
        expect("chat-long-end", "chat-long-scrolled", "chat-long-top")
        launch()
        openChat("Audit long answer")
        let transcript = element("chat.transcript")
        inBothOrientations {
            for _ in 0..<3 { scroll(up: false, in: transcript) }
            let arrow = element("chat.scrollToBottom")
            XCTAssertTrue(arrow.waitForExistence(timeout: 6), "no ↓ button with the reader away from the end")
            // Once: a button that needs more taps is broken.
            tap(arrow, "the ↓ button")
            assertEndOfReplyShows()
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
        openChat("Audit long answer")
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
        assertEndOfReplyShows()
        guard let after = rows().map(\.frame.minX).min() else { return XCTFail("no transcript row on screen after the jump") }
        snap("chat-rotate-jump")
        layoutFault(if: abs(after - before) > 1, "the column moved \(before - after) pt sideways with the jump to the end")
        rotate(landscape: false)
    }

    /// The reply's action row is its very end. Its button, not the row: a container never reads as hittable for sure.
    private func assertEndOfReplyShows() {
        let copy = element("chat.turn.copy")
        layoutFault(
            if: !UITestSupport.waitUntil(timeout: 4) { copy.exists && copy.isHittable },
            "one tap of the ↓ button did not bring the end of the reply into view"
        )
    }

    func testChatSheets() throws {
        expect("chat-context-sheet", "chat-menu", "chat-model-picker")
        launch()
        openChat("Audit long answer")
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
        openChat("Audit long answer")
        let composer = element("composer.text")
        inBothOrientations {
            composer.tap()
            pause(1.2)
            snap("composer-keyboard")
            composer.typeText("one\ntwo\nthree\nfour\nfive\nsix\nseven")
            pause(0.8)
            snap("composer-seven-lines")
            if isLandscape {
                layoutFault(if: composer.frame.height > 90, "seven lines make the field tall in landscape (two lines is about 56)")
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
            XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard did not go with the drag")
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
            tap(app.buttons["composer.dictate"], "the dictate button of the empty composer", timeout: 3)
            // The microphone prompt is the system's: it is answered here, never shot over the bar.
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].firstMatch
            if allow.waitForExistence(timeout: 3) { allow.tap() }
            pause(1.5)
            XCTAssertTrue(element("composer.recording").waitForExistence(timeout: 5), "dictation did not start")
            snap("composer-recording")
            tap(app.buttons["composer.record.cancel"], "the recording's Cancel", timeout: 2)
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
            XCTAssertTrue(element("chat.tool").waitForExistence(timeout: 5), "the chat has no tool row")
            snap("chat-tool-row")
            tap(element("chat.tool"), "the tool row")
            XCTAssertTrue(app.staticTexts["ARGUMENTS"].waitForExistence(timeout: 5), "the tool row did not expand")
            snap("chat-tool-expanded")
            tap(element("chat.tool"), "the expanded tool row")
        }
        openChat("Audit patch")
        inBothOrientations {
            jumpToEnd()
            // Two calls (write, then patch), a row each.
            let rows = app.descendants(matching: .any).matching(identifier: "chat.tool")
            XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 5), "the patch chat has no two tool rows")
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
            tap(reasoning, "the reasoning row")
            snap("reasoning-tools-expanded")
            tap(reasoning, "the expanded reasoning row")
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
        tap(app.buttons["approval.deny"], "Deny", timeout: 5)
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
        tap(app.buttons["approval.once"], "Allow Once", timeout: 5)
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
        guard card.exists, bar.exists else { return XCTFail("no clarify card or navigation bar to compare") }
        layoutFault(if: card.frame.minY < bar.frame.maxY - 2, "the clarify card is under the navigation bar")
    }

    func testBusy() throws {
        expect("busy-streaming-keyboard", "busy-streaming", "busy-steered-keyboard", "busy-queue-keyboard")
        // The queue's badge and its popover are what a phone on its side shows instead of the strip.
        expectLandscape("busy-queue-popover")
        launch()
        inBothOrientations {
            startNewChat()
            // "endless": the reply streams until it is stopped, however long the shots take.
            send("slow endless long answer please")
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
            if isLandscape {
                snap("busy-queue-keyboard")
                tap(element("composer.queue.badge"), "the queue badge", timeout: 2)
                XCTAssertTrue(element("composer.queue.title").waitForExistence(timeout: 5), "the badge did not list the queue")
                snap("busy-queue-popover")
                tapAway()
            } else {
                XCTAssertTrue(element("composer.queue.title").waitForExistence(timeout: 5), "the queue strip is missing")
                snap("busy-queue-keyboard")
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
            tap(element("chat.tool"), "the failed tool's row", timeout: 5)
            XCTAssertTrue(element("chat.tool").label.contains("failed"), "the row does not say the call failed")
            XCTAssertTrue(app.staticTexts["RESULT"].waitForExistence(timeout: 5), "the failed call shows no result")
            snap("board-failed-tool")
            tap(element("chat.tool"), "the failed tool's row", timeout: 5)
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
            let reply = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'See the docs'")).firstMatch
            XCTAssertTrue(reply.waitForExistence(timeout: 4), "the reply with the link is missing")
            linkPoint(in: reply).press(forDuration: 1.2)
            let linkMenu = app.buttons["Copy Link"].waitForExistence(timeout: 4)
            snap("board-link-menu")
            XCTAssertTrue(linkMenu, "the link menu did not open")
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
        guard keyboard.waitForExistence(timeout: 3), element.exists else { return XCTFail("\(what): no keyboard or no field") }
        layoutFault(
            if: element.frame.maxY > keyboard.frame.minY + 0.5,
            "\(what) is covered by the keyboard: field \(element.frame) keyboard \(keyboard.frame)"
        )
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
