import XCTest

/// Artifacts of every kind (CSV, picture, GIF, PDF, code, diff), the preview card and its viewer, Files, the in-app
/// browser, the share sheet and a toast.
@MainActor
final class ArtifactsAuditTests: AuditCase {
    /// The picture of the image chat (its thumbnail).
    private func chatPicture() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Image attachment'")).firstMatch
    }

    /// The file of an artifact page is there: the loader is gone and the page did not end in one of its "cannot show it" states.
    /// Told by what they show (the loader's Cancel, their titles): the page's identifier takes the place of theirs.
    private func assertFileShows(_ what: String) {
        let loading = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 30) { !loading.exists }, "\(what): the file is still loading")
        let failures = [
            "Can't Open File", "Can't Open", "Can't Load Picture", "Couldn't Load Picture", "Not on the Host", "Artifact Not Found",
            "Can't Read Contact",
        ]
        for failure in failures {
            XCTAssertFalse(app.staticTexts[failure].exists, "\(what): \(failure)")
        }
        XCTAssertFalse(element("artifacts.detail.failed").exists || element("artifacts.detail.loading").exists, "\(what): no file")
    }

    /// The system's share sheet (it runs out of process; this is its root in the app's tree).
    private var shareSheet: XCUIElement { app.otherElements["ActivityListView"] }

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
        assertFileShows(shotName)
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
            tap(cell, "the long table cell", timeout: 3)
            XCTAssertTrue(element("artifacts.detail.table.cell").waitForExistence(timeout: 5), "the cell's detail did not open")
            pause(1.0)
            snap("artifact-csv-cell")
            closeSheet()
            closeSheet()
        }
    }

    /// What the screen says in a label or a value. Across every kind of element: the system's contact page builds its rows
    /// its own way, and text the app shows raw may be a text view's value.
    private func onScreen(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    /// From the lower edge: on its side the page is a strip there, which `swipeUp`, from the middle of the window, misses.
    private func scrollContactDown() {
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        pause(1.0)
    }

    /// The system's contact page, not the file's text. `phone` is a run of the number's digits (the page formats numbers).
    private func assertContactPage(_ name: String, phone: String) {
        XCTAssertTrue(onScreen(name).waitForExistence(timeout: 8), "the contact page does not show (or cannot be read): \(name)")
        // On its side the number is below the fold, and a row that is not on screen is not in the tree.
        if !onScreen(phone).waitForExistence(timeout: 2) { scrollContactDown() }
        XCTAssertTrue(onScreen(phone).waitForExistence(timeout: 5), "the contact page of \(name) shows no number with \(phone)")
        XCTAssertFalse(onScreen("BEGIN:VCARD").exists, "the card of \(name) is shown as raw text")
    }

    func testArtifactContact() throws {
        expect("chat-contact", "artifact-contact", "artifact-contact-new", "artifact-contact-list", "artifact-contact-from-list")
        launch()
        // "Audit contact" is part of the list chat's title too: it is seeded after it, so its row is the upper one.
        openChat("Audit contact")
        inBothOrientations {
            jumpToEnd()
            snap("chat-contact")
            openFirstArtifact(list: nil, detail: "artifact-contact")
            assertContactPage("Ada Lovelace", phone: "7946")
            // Adding the contact needs nothing of the app but must not take it down.
            let create = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Create New Contact'")).firstMatch
            for _ in 0..<6 where !(create.exists && create.isHittable) { scrollContactDown() }
            tap(create, "Create New Contact", timeout: 5)
            pause(2.5)
            snap("artifact-contact-new")
            XCTAssertEqual(app.state, .runningForeground, "the app is gone after Create New Contact")
            let cancel = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Cancel' OR label == 'Close'")).firstMatch
            tap(cancel, "Cancel of the new contact", timeout: 5)
            pause(1.0)
            tap(element("artifacts.detail.menu"), "the page's menu")
            tap(app.buttons["Show Source"].firstMatch, "Show Source", timeout: 5)
            XCTAssertTrue(onScreen("BEGIN:VCARD").waitForExistence(timeout: 10), "Show Source did not show the card's text")
            closeArtifacts()
        }
        popToRoot("chats.list")
        openChat("Audit contact list")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-contact-list")
            XCTAssertTrue(onScreen("Ada Lovelace").waitForExistence(timeout: 8), "the list has no Ada Lovelace")
            XCTAssertFalse(onScreen("BEGIN:VCARD").exists, "the cards are shown as raw text")
            let grace = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Grace Hopper'")).firstMatch
            tap(grace, "Grace Hopper in the list of contacts", timeout: 5)
            assertContactPage("Grace Hopper", phone: "0142")
            pause(1.0)
            snap("artifact-contact-from-list")
            closeArtifacts()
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
            tap(picture, "the picture of the image chat", timeout: 3)
            XCTAssertTrue(element("fileviewer.done").waitForExistence(timeout: 8), "the picture did not open full screen")
            pause(2.5)
            snap("image-viewer")
            closeSheet()
            openFirstArtifact(list: nil, detail: "artifact-image")
            closeSheet()
        }
    }

    /// The animation, the document and the source file: one launch, the chats differ.
    func testArtifactViewers() throws {
        expect("artifact-gif", "artifact-pdf", "artifact-code")
        launch()
        let pages = [("Audit gif", "artifact-gif", 3.0), ("Audit pdf", "artifact-pdf", 4.0), ("code file", "artifact-code", 2.5)]
        for (chat, shot, wait) in pages {
            openChat(chat)
            inBothOrientations {
                openFirstArtifact(list: nil, detail: shot, pause: wait)
                closeSheet()
            }
            popToRoot("chats.list")
        }
    }

    func testArtifactPatch() throws {
        expect("artifact-patch", "artifact-patch-changes")
        launch()
        openChat("Audit patch")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-patch")
            tap(app.buttons["Changes"].firstMatch, "the Changes segment", timeout: 3)
            // By its words: the page's own identifier takes the place of the changes view's.
            let removed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Removed:' AND label CONTAINS 'return 1'"))
            XCTAssertTrue(removed.firstMatch.waitForExistence(timeout: 5), "the changes did not show the removed line")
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
            XCTAssertTrue(line.waitForExistence(timeout: 3), "the diff's long added line is not on screen")
            // Read before the first drag: the line's start leaves the screen with it.
            let height = line.frame.midY / app.windows.firstMatch.frame.height
            let start = line.frame.minX
            dragSideways(atHeight: height, towardsEnd: true)
            XCTAssertTrue(!line.exists || line.frame.minX < start - 20, "the diff block did not scroll sideways")
            snap("chat-diff-scrolled")
            // The block keeps its sideways offset through a turn of the phone: back to its start, or the next orientation's
            // first shot would show it scrolled too (the two shots of the pair were the same picture).
            dragSideways(atHeight: height, towardsEnd: false)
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
            // A note, not a failure: where the card stands is the work of the drags above, and the reader can scroll on.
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
            tap(element("fileviewer.done"), "the viewer's Done", timeout: 2)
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
            // Folders come first: the seeded project.
            let entry = app.elements(withIdentifierPrefix: "files.row.").matching(NSPredicate(format: "label BEGINSWITH 'project'"))
            tap(entry.firstMatch, "the project folder of the files sheet", timeout: 4)
            XCTAssertTrue(app.staticTexts["notes.txt"].waitForExistence(timeout: 8), "the folder did not open")
            pause(2.0)
            snap("files-entry")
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
            let reply = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'See the docs'")).firstMatch
            XCTAssertTrue(reply.waitForExistence(timeout: 3), "the reply with the link is missing")
            linkPoint(in: reply).tap()
            // The browser is a remote view: its Done button is never reported hittable, so its centre is tapped.
            let done = app.buttons.matching(NSPredicate(format: "identifier == 'Close' AND label == 'Done'")).firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 10), "the link did not open the in-app browser")
            pause(3.5)
            snap("in-app-browser")
            // A tap while the browser still loads is swallowed: again until it is gone.
            for _ in 0..<4 where done.exists {
                done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                _ = UITestSupport.waitUntil(timeout: 6) { !done.exists }
            }
            XCTAssertFalse(done.exists, "the in-app browser did not close")
            tap(element("chat.turn.share"), "the share button")
            XCTAssertTrue(shareSheet.waitForExistence(timeout: 8), "the share sheet did not open")
            pause(1.0)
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
            waitForReply()
        }
        inBothOrientations {
            dragKeyboardAway()
            jumpToEnd()
            chatMenu("artifacts")
            XCTAssertTrue(element("artifacts.sheet").waitForExistence(timeout: 10), "the artifacts sheet did not open")
            if !isLandscape {
                // The four turns' cards, one of each kind: the page, the patched file, the picture, the table.
                for name in [".html", ".py", "pic.png", "data.csv"] {
                    let card = app.elements(withIdentifierPrefix: "artifacts.row.")
                        .matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
                    XCTAssertTrue(card.waitForExistence(timeout: 10), "no \(name) card in the grid")
                }
            }
            pause(3.0)
            snap("artifacts-grid")
            closeArtifacts()
            let turn = app.buttons.matching(NSPredicate(format: "identifier == 'chat.turn.artifacts'")).firstMatch
            tap(turn, "a turn's artifacts button", timeout: 4)
            XCTAssertTrue(element("artifacts.all").waitForExistence(timeout: 8), "the turn's list has no footer to show all")
            pause(3.0)
            snap("artifacts-turn")
            closeArtifacts()
        }
    }

    /// The sheet opened while the reply still streams has no canvas yet, and gets it when the turn ends, without being opened
    /// again.
    func testArtifactsSheetWhileStreaming() throws {
        launch()
        startNewChat()
        send("slow canvas please")
        XCTAssertTrue(app.buttons["composer.stop"].waitForExistence(timeout: 60), "the turn did not start")
        dragKeyboardAway()
        chatMenu("artifacts")
        XCTAssertTrue(element("artifacts.sheet").waitForExistence(timeout: 10), "the artifacts sheet did not open")
        XCTAssertTrue(element("artifacts.empty").waitForExistence(timeout: 5), "the sheet was not opened before the canvas was there")
        snap("artifacts-streaming")
        XCTAssertTrue(
            app.buttons["artifacts.filter.canvases"].waitForExistence(timeout: 120), "the open sheet never showed the finished canvas"
        )
        snap("artifacts-streaming-done")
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
            tap(app.navigationBars.buttons.element(boundBy: 0), "the new folder's back button", timeout: 2)
            closeSheet()
        }
    }

    /// The system share sheet of the link chat, then Hermes in it (the extension): its compose page.
    func testShareExtension() throws {
        expectPortrait("share-extension")
        launch()
        openChat("Audit link")
        rotate(landscape: false)
        jumpToEnd()
        tap(element("chat.turn.share"), "the share button")
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 8), "the share sheet did not open")
        // Within the sheet: the application itself is labelled "Hermes" too.
        let hermes = shareSheet.cells["Hermes"].firstMatch
        // With many share targets on the phone it is behind "More".
        if !hermes.waitForExistence(timeout: 5) { tapIfPresent(shareSheet.cells["More"].firstMatch) }
        tap(hermes, "Hermes in the share sheet", timeout: 5)
        XCTAssertTrue(element("share.send").waitForExistence(timeout: 15), "the share extension's compose page did not open")
        pause(1.0)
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
        XCTAssertTrue(
            springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Needs your approval'")).firstMatch
                .waitForExistence(timeout: 10),
            "no Live Activity waits on the Lock Screen"
        )
        pause(1)
        snap("liveactivity-lock")
    }
}
