import XCTest

/// Artifacts of every kind (CSV, picture, GIF, PDF, code, diff), the preview card and its viewer, Files, the in-app
/// browser, the share sheet and a toast.
@MainActor
final class ArtifactsAuditTests: AuditCase {
    /// The picture of the image chat (its thumbnail).
    private func chatPicture() -> XCUIElement {
        app.images.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.image' OR label CONTAINS[c] 'pic.png'")).firstMatch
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
            let cell = element("artifacts.detail.table.cell")
            if tapIfPresent(cell, timeout: 3) {
                pause(1.0)
                snap("artifact-csv-cell")
                closeSheet()
            } else {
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

    func testArtifactCodeAndDiff() throws {
        expect("artifact-code", "artifact-patch", "artifact-patch-changes", "chat-diff-block")
        launch()
        openChat("code file")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-code")
            closeSheet()
        }
        openChat("Audit patch")
        inBothOrientations {
            openFirstArtifact(list: nil, detail: "artifact-patch")
            let changes = app.buttons["Changes"].firstMatch
            if !tapIfPresent(changes, timeout: 3) { tapIfPresent(element("artifacts.detail.changes"), timeout: 2) }
            pause(1.2)
            snap("artifact-patch-changes")
            closeSheet()
        }
        openChat("Audit diff")
        inBothOrientations {
            jumpToEnd()
            snap("chat-diff-block")
        }
    }

    func testPreviewCard() throws {
        expect("chat-preview-card", "preview-viewer")
        launch()
        openChat("preview card")
        inBothOrientations {
            jumpToEnd()
            pause(2.0)
            snap("chat-preview-card")
            let card = element("chat.preview.page")
            let open = app.buttons["Open"].firstMatch
            if !tapIfPresent(open, timeout: 3) { tapIfPresent(card, timeout: 2) }
            XCTAssertTrue(element("canvas.viewer").waitForExistence(timeout: 10), "the preview viewer did not open")
            pause(3)
            snap("preview-viewer")
            if !tapIfPresent(element("canvas.done"), timeout: 2) { closeSheet() }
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
            let link = app.links.firstMatch
            if tapIfPresent(link, timeout: 3) {
                pause(3.5)
                snap("in-app-browser")
                closeSheet()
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
            picture.press(forDuration: 1.2)
            tap(app.buttons["chat.image.copy"].firstMatch, "the Copy item", timeout: 5)
            XCTAssertTrue(element("toast").waitForExistence(timeout: 4), "no toast after Copy")
            snap("toast-copied", settle: 0.2)
            pause(4)
        }
    }
}
