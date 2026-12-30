import XCTest

/// Artifacts of every kind (CSV, picture, GIF, PDF, code, diff), the preview card and its viewer, Files, the in-app
/// browser, the share sheet and a toast.
@MainActor
final class ArtifactsAuditTests: AuditCase {
    /// The picture of the image chat (its thumbnail).
    private func chatPicture() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Image attachment'")).firstMatch
    }

    /// Opens the artifacts sheet of the open chat and its first row; `shotName` is the shot of the detail page.
    private func openFirstArtifact(list listShot: String?, detail shotName: String, pause wait: TimeInterval = 2.5) {
        chatMenu("artifacts")
        XCTAssertTrue(element("artifacts.sheet").waitForExistence(timeout: 10), "the artifacts sheet did not open")
        pause(1.0)
        if let listShot { snap(listShot) }
        let row = app.elements(withIdentifierPrefix: "artifacts.row.").firstMatch
        tap(row, "the first artifact row")
        XCTAssertTrue(element("artifacts.detail").waitForExistence(timeout: 10), "the artifact page did not open")
        pause(wait)
        snap(shotName)
    }

    func testArtifactCSV() throws {
        expect("chat-csv", "artifacts-list", "artifact-csv", "artifact-csv-cell")
        launch()
        openChat("csv table")
        inBothOrientations {
            jumpToEnd()
            snap("chat-csv")
            openFirstArtifact(list: "artifacts-list", detail: "artifact-csv")
            // A table cell's text opens its detail (long values are read there).
            let cell = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'longer note for row number 3'")).firstMatch
            if tapIfPresent(cell, timeout: 3), element("artifacts.detail.table.cell").waitForExistence(timeout: 3) {
                pause(1.0)
                snap("artifact-csv-cell")
                closeSheet()
            } else {
                defect("no cell detail opened from a table cell tap; the cell shot repeats the table")
                snap("artifact-csv-cell")
            }
            closeSheet()
        }
    }

    func testArtifactPicture() throws {
        expect("chat-image", "image-viewer", "artifact-image")
        launch()
        openChat("Audit image")
        inBothOrientations {
            jumpToEnd()
            snap("chat-image")
            let picture = chatPicture()
            if tapIfPresent(picture, timeout: 3) {
                pause(2.5)
                snap("image-viewer")
                closeSheet()
            } else {
                defect("no tappable picture found in the image chat; the viewer shot repeats the chat")
                snap("image-viewer")
            }
            openFirstArtifact(list: nil, detail: "artifact-image")
            closeSheet()
        }
    }

    func testArtifactGIF() throws {
        expect("artifact-gif")
        launch()
        openChat("Audit gif")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-gif", pause: 3)
            closeSheet()
        }
    }

    func testArtifactPDF() throws {
        expect("artifact-pdf")
        launch()
        openChat("Audit pdf")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-pdf", pause: 4)
            closeSheet()
        }
    }

    /// One test per chat: a test that goes through three chats ran past the point where the small phone's simulator went to its
    /// lock screen (every run of the old single test failed there after the first chat), so each chat has its own launch.
    func testArtifactCode() throws {
        expect("artifact-code")
        launch()
        openChat("code file")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-code")
            closeSheet()
        }
    }

    func testArtifactPatch() throws {
        expect("artifact-patch", "artifact-patch-changes")
        launch()
        openChat("Audit patch")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-patch")
            let changes = app.buttons["Changes"].firstMatch
            if !tapIfPresent(changes, timeout: 3) { tapIfPresent(element("artifacts.detail.changes"), timeout: 2) }
            pause(1.2)
            snap("artifact-patch-changes")
            closeSheet()
        }
    }

    /// A drag of the reader's finger sideways at `fraction` of the window's height (`towardsEnd`: the content goes left).
    private func dragSideways(atHeight fraction: CGFloat, towardsEnd: Bool) {
        let window = app.windows.firstMatch
        let y = min(max(fraction, 0.2), 0.8)
        let start = CGVector(dx: towardsEnd ? 0.85 : 0.15, dy: y)
        let end = CGVector(dx: towardsEnd ? 0.15 : 0.85, dy: y)
        window.coordinate(withNormalizedOffset: start)
            .press(
                forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: end),
                withVelocity: .fast, thenHoldForDuration: 0.1
            )
        pause(0.8)
    }

    func testChatDiff() throws {
        expect("chat-diff-block", "chat-diff-scrolled")
        launch()
        openChat("Audit diff")
        inBothOrientations {
            jumpToEnd()
            snap("chat-diff-block")
            // A line longer than the block: the block still scrolls sideways and the bands keep spanning it.
            let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Added:'")).firstMatch
            let found = line.waitForExistence(timeout: 3)
            if !found { defect("the diff's long added line is not on screen: the block cannot be shown scrolled") }
            if found {
                // Read before the first drag: the line's start leaves the screen with it.
                let height = line.frame.midY / app.windows.firstMatch.frame.height
                dragSideways(atHeight: height, towardsEnd: true)
                snap("chat-diff-scrolled")
                // The block keeps its sideways offset through a turn of the phone: back to its start, or the next orientation's
                // first shot would show it scrolled too (the two shots of the pair were the same picture).
                dragSideways(atHeight: height, towardsEnd: false)
            } else {
                snap("chat-diff-scrolled")
            }
        }
    }

    func testPreviewCard() throws {
        expect("chat-preview-card", "preview-viewer")
        launch()
        openChat("preview card")
        inBothOrientations {
            jumpToEnd()
            pause(2.0)
            let open = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Open '")).firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 10), "the preview card's Open button is missing")
            let bar = app.navigationBars.firstMatch.frame
            let transcript = element("chat.transcript")
            // At the end the actions under the reply sit below the card; the card itself must be able to stand whole between the
            // navigation bar and the composer, so the reader's finger brings it there: drag the content down until the Open
            // header is just under the bar. A card taller than the room cannot (its header stays under the bar).
            for _ in 0..<2 where open.frame.minY < bar.maxY + 6 {
                let shift = bar.maxY + 10 - open.frame.minY
                let from = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
                let to = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2 + shift / transcript.frame.height))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
                pause(0.8)
            }
            snap("chat-preview-card")
            let composer = element("composer.text").frame
            if open.frame.minY < bar.maxY - 2 || open.frame.maxY > composer.minY {
                defect(
                    "the preview card's Open header is at \(Int(open.frame.minY))…\(Int(open.frame.maxY)) pt, "
                        + "the room is \(Int(bar.maxY))…\(Int(composer.minY))"
                )
            }
            tap(open, "the Open button of the preview card")
            XCTAssertTrue(element("fileviewer.sheet").waitForExistence(timeout: 10), "the preview viewer did not open")
            pause(3)
            snap("preview-viewer")
            if !tapIfPresent(element("fileviewer.done"), timeout: 2) { closeSheet() }
            pause(0.8)
        }
    }

    func testFiles() throws {
        expect("files-sheet", "files-entry")
        launch()
        openChat("csv table")
        inBothOrientations {
            chatMenu("files")
            XCTAssertTrue(element("files.sheet").waitForExistence(timeout: 10), "the files sheet did not open")
            pause(2.0)
            snap("files-sheet")
            let entry = app.elements(withIdentifierPrefix: "files.row.").firstMatch
            if tapIfPresent(entry, timeout: 4) {
                pause(2.0)
                snap("files-entry")
            } else {
                snap("files-entry")
            }
            closeSheet()
        }
    }

    func testBrowserAndShare() throws {
        expect("chat-link", "in-app-browser", "share-sheet")
        launch()
        openChat("Audit link")
        inBothOrientations {
            jumpToEnd()
            snap("chat-link")
            // The link is inline in the reply's text: tap on "the docs" (after "See ").
            let reply = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'See the docs'")).firstMatch
            if reply.waitForExistence(timeout: 3) {
                reply.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 64, dy: 0)).tap()
                pause(3.5)
                snap("in-app-browser")
                let done = app.buttons.matching(NSPredicate(format: "identifier == 'Close' AND label == 'Done'")).firstMatch
                // The browser is a remote view: its Done button is never reported hittable, so tap its centre.
                if done.waitForExistence(timeout: 10) {
                    // A tap while the browser still loads is swallowed: again until it is gone.
                    for _ in 0..<4 where done.exists {
                        done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                        _ = UITestSupport.waitUntil(timeout: 6) { !done.exists }
                    }
                } else {
                    closeSheet()
                }
            } else {
                defect("no link found in the link chat; the in-app browser shot repeats the chat")
                snap("in-app-browser")
            }
            tap(element("chat.turn.share"), "the share button")
            pause(2.0)
            snap("share-sheet")
            closeSheet()
            tapAway()
        }
    }

    func testToast() throws {
        expect("toast-copied")
        launch()
        openChat("Audit image")
        inBothOrientations {
            jumpToEnd()
            let picture = chatPicture()
            XCTAssertTrue(picture.waitForExistence(timeout: 8), "no picture in the image chat")
            let menuCopy = app.buttons.matching(
                NSPredicate(format: "label == 'Copy' AND NOT identifier BEGINSWITH 'chat.turn'")
            ).firstMatch
            // The centre first; in landscape the picture is taller than the window and its centre can sit under the
            // navigation bar, so then its lower and upper parts.
            var copy = menuCopy
            for offset in [0.5, 0.85, 0.65, 0.35] {
                picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: offset)).press(forDuration: 1.2)
                if element("chat.image.copy").waitForExistence(timeout: 3) { copy = element("chat.image.copy"); break }
                if menuCopy.exists { break }
                if element("fileviewer.done").exists { closeSheet() }
            }
            tap(copy, "the Copy item", timeout: 5)
            XCTAssertTrue(element("toast").waitForExistence(timeout: 4), "no toast after Copy")
            snap("toast-copied", settle: 0.2)
            pause(4)
        }
    }

    // MARK: Design-board screens (the artifacts grid, an empty folder, the share extension, the Lock Screen activity)

    private func closeArtifacts() {
        if !tapIfPresent(app.buttons["artifacts.done"], timeout: 3) { closeSheet() }
        pause(0.9)
    }

    /// A new chat that made a page, a patched file, a picture and a table, over four turns: the artifacts grid with every kind of
    /// card, then the newest turn's list with the "more from earlier turns" footer.
    func testArtifactsGrid() throws {
        expect("artifacts-grid", "artifacts-turn")
        launch()
        startNewChat()
        for prompt in ["page please", "patch please", "image please", "csv please"] {
            send(prompt)
            pause(14)
        }
        inBothOrientations {
            dragKeyboardAway()
            jumpToEnd()
            chatMenu("artifacts")
            XCTAssertTrue(element("artifacts.sheet").waitForExistence(timeout: 10), "the artifacts sheet did not open")
            pause(3.0)
            snap("artifacts-grid")
            closeArtifacts()
            let turn = app.buttons.matching(NSPredicate(format: "identifier == 'chat.turn.artifacts'")).firstMatch
            if tapIfPresent(turn, timeout: 4) {
                pause(3.0)
                snap("artifacts-turn")
                closeArtifacts()
            } else {
                defect("no turn artifacts button found; the turn shot repeats the grid")
                snap("artifacts-turn")
            }
        }
    }

    /// A new chat with a fenced html block: the artifacts grid under the Canvases chip.
    func testArtifactsCanvases() throws {
        expect("artifacts-canvases", "artifacts-canvases-chat")
        launch()
        startNewChat()
        send("canvas please")
        waitForReply()
        inBothOrientations {
            dragKeyboardAway()
            jumpToEnd()
            snap("artifacts-canvases-chat")
            chatMenu("artifacts")
            XCTAssertTrue(element("artifacts.sheet").waitForExistence(timeout: 10), "the artifacts sheet did not open")
            pause(2.0)
            tap(app.buttons["artifacts.filter.canvases"].firstMatch, "the Canvases chip")
            pause(2.0)
            snap("artifacts-canvases")
            closeArtifacts()
        }
    }

    /// A folder made on the spot and left empty: the empty panel under the path bar.
    func testFilesEmpty() throws {
        expect("files-empty")
        launch()
        openChat("csv table")
        inBothOrientations {
            chatMenu("files")
            XCTAssertTrue(element("files.sheet").waitForExistence(timeout: 10), "the files sheet did not open")
            pause(1.5)
            tap(element("files.add"), "the add button")
            tap(app.buttons["files.new.folder"].firstMatch, "New Folder", timeout: 4)
            let field = app.alerts.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 4), "the new folder alert has no field")
            field.typeText("exports-\(Int(Date().timeIntervalSince1970) % 100_000)")
            tap(app.alerts.buttons["Create"].firstMatch, "Create")
            pause(2.5)
            snap("files-empty")
            // The new folder is a pushed page (no Done there): back to the root, then close.
            tapIfPresent(app.navigationBars.buttons.element(boundBy: 0), timeout: 2)
            closeSheet()
        }
    }

    /// The system share sheet of the link chat, then Hermes in it (the extension), when the sheet offers it.
    func testShareExtension() throws {
        launch()
        openChat("Audit link")
        rotate(landscape: false)
        jumpToEnd()
        tap(element("chat.turn.share"), "the share button")
        pause(2.5)
        let hermes = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Hermes'")).firstMatch
        if tapIfPresent(hermes, timeout: 5) {
            pause(3.5)
        } else {
            defect("Hermes is not offered in the share sheet's app row")
        }
        snap("share-extension")
    }

    /// An approval waits, the phone locks: the Live Activity on the Lock Screen.
    func testLiveActivityLock() throws {
        launch()
        startNewChat()
        send("approve docker long please")
        XCTAssertTrue(element("chat.approval").waitForExistence(timeout: 60), "the approval card did not appear")
        XCUIDevice.shared.press(.home)
        pause(4)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        pause(4)
        // The first activity asks "Allow Live Activities?" on the Lock Screen: allow, so the card is whole.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN {'Allow', 'Always Allow'}")).firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        pause(3)
        snap("liveactivity-lock")
    }
}
