import XCTest

/// The layout-sensitive scenarios in portrait and landscape: the subset run on the small phone (`scripts/ux-lab.sh <small phone>
/// --subset`). Each scenario runs its body in both orientations and checks the invariants in each.
@MainActor
final class UXSubsetTests: UXCase {
    func testChatChromeIdleKeyboardStreamingQueue() throws {
        let chat = startOnFixture("subset-chrome", send: "tool please")
        inBothOrientations {
            let side = isLandscape ? "landscape" : "portrait"
            checkChatScreen("idle \(side)")
            checkA11yTargets("idle \(side)")
            typeDraft(marker("sub"))
            pause(0.8)
            shot("keyboard-\(side)")
            checkLayout("keyboard up \(side)")
            checkKeyboard("keyboard up \(side)")
            composerField.typeText(" drip")
            tapSendNow()
            _ = waitRunning(10)
            pause(2)
            shot("streaming-\(side)")
            checkChatScreen("streaming \(side)")
            checkKeyboard("streaming \(side)")
            // A queued message while it streams.
            typeDraft(marker("qd short"))
            if queueButton.exists, queueButton.isEnabled { queueButton.tap() }
            pause(1)
            shot("queued-\(side)")
            checkChatScreen("queue strip \(side)")
            checkKeyboard("queue strip \(side)")
            dragKeyboardAway()
            if isRunning {
                stopButton.tap()
            } else if queueButton.exists {
                // "Add to queue" is offered only while a turn runs: a running turn with no Stop to reach is the finding, not the
                // "Working" the header then (rightly) goes on showing.
                finding("stop", "a turn runs (\"Add to queue\" is offered) but there is no Stop button \(side)")
            }
            _ = waitIdle(60)
        }
        checkIdle("subset chrome end", allowQueue: true)
        _ = chat
    }

    func testApprovalCardBothOrientations() throws {
        let chat = startOnFixture("subset-approval")
        sendAndWait(marker("approve please"))
        XCTAssertTrue(app.buttons["approval.once"].firstMatch.waitForExistence(timeout: 40), "no approval card")
        inBothOrientations {
            let side = isLandscape ? "landscape" : "portrait"
            pause(1)
            shot("approval-\(side)")
            checkChatScreen("approval card \(side)")
            checkKeyboard("approval card \(side)")
            // The card's buttons are reachable (hittable) and clear of the composer.
            for id in ["approval.once", "approval.deny"] {
                let button = app.buttons[id].firstMatch
                if !(button.exists && button.isHittable) { finding("layout", "\(id) is not reachable on the approval card in \(side)") }
            }
        }
        app.buttons["approval.once"].firstMatch.tap()
        verifySettled(chat, "approval subset")
    }

    func testHeaderBackSwipeAndSheetsBothOrientations() throws {
        _ = startOnFixture("subset-header", send: "tool please")
        inBothOrientations {
            let side = isLandscape ? "landscape" : "portrait"
            checkLayout("header \(side)")
            let barBefore = navBarPNG()
            edgeSwipe(to: 0.2, hold: 0.6)
            pause(1.5)
            checkLayout("after a cancelled back swipe \(side)")
            if let change = barChange(from: barBefore, to: navBarPNG(), name: "bar-\(side)") { finding("header", "the navigation bar changed after a cancelled back swipe in \(side): \(change)") }
            tap(app.buttons["chat.context"], "the context gauge")
            _ = element("context.sheet").waitForExistence(timeout: 6)
            shot("context-\(side)")
            let done = app.buttons["Done"].firstMatch
            if !(done.exists && done.isHittable) { finding("sheet", "no reachable Done on the context sheet in \(side)") }
            closeSheet()
            app.buttons["composer.model"].tap()
            _ = element("model.picker").waitForExistence(timeout: 6)
            shot("model-\(side)")
            closeSheet()
            checkChatScreen("after the sheets \(side)")
        }
    }

    func testDynamicTypeBothOrientations() throws {
        let chat = fixtureChat("subset-type", send: "tool please")
        simDirty = true
        UXHost.sim("ui", "$UDID", "content_size", "accessibility-extra-extra-extra-large")
        start()
        open(chat)
        inBothOrientations {
            let side = isLandscape ? "landscape" : "portrait"
            shot("xxxl-\(side)")
            checkChatScreen("XXXL \(side)")
            typeDraft(marker("big"))
            shot("xxxl-keyboard-\(side)")
            checkLayout("XXXL keyboard \(side)")
            checkKeyboard("XXXL keyboard \(side)")
            dragKeyboardAway()
        }
    }
}
