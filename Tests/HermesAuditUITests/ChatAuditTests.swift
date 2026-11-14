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
        expect("chat-context-sheet", "chat-menu", "chat-model-picker", "chat-reasoning-menu")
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

            tap(element("composer.reasoning"), "the reasoning pill")
            snap("chat-reasoning-menu")
            tapAway()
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
            tapIfPresent(app.buttons["composer.addToQueue"], timeout: 2)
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
            tap(app.buttons["composer.addToQueue"], "the add to queue button", timeout: 5)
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
