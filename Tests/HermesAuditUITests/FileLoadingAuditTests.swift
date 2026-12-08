import XCTest

/// The file page while the file is still coming, for each kind: frames from the tap that opens the page (the dashboard sits
/// behind `scripts/mock/throttle_proxy.py`, so a file takes seconds). `HERMES_AUDIT_SERVER` must be the proxy's address.
@MainActor
final class FileLoadingAuditTests: AuditCase {
    /// Writes the screen every `interval` seconds for `duration` seconds as `loading-<name>-<n>-portrait.png`.
    private func frames(_ name: String, duration: TimeInterval = 6, interval: TimeInterval = 0.5) {
        let start = Date()
        var index = 0
        while Date().timeIntervalSince(start) < duration {
            snap("loading-\(name)-\(index)", settle: 0)
            index += 1
            pause(interval)
        }
    }

    private func openArtifact(chat title: String, name: String, duration: TimeInterval = 6) {
        launch()
        openChat(title)
        jumpToEnd()
        chatMenu("artifacts")
        XCTAssertTrue(element("artifacts.sheet").waitForExistence(timeout: 10), "the artifacts sheet did not open")
        pause(1.0)
        let row = app.elements(withIdentifierPrefix: "artifacts.row.").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        frames(name, duration: duration)
    }

    /// The proxy answers the first file request with an error: the page says so, and Try Again loads the file.
    func testFailureThenRetry() throws {
        openArtifact(chat: "Audit pdf", name: "failed", duration: 3.5)
        tap(app.buttons["Try Again"].firstMatch, "Try Again")
        frames("retried", duration: 4)
    }

    /// Closes the page a second into the download (the proxy log must say the transfer was cut).
    func testCloseMidDownload() throws {
        openArtifact(chat: "Audit pdf", name: "cancel", duration: 1.5)
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() }
        pause(4)
    }

    /// The loader in landscape (short height, side insets).
    func testLandscapeLoader() throws {
        launch()
        openChat("Audit pdf")
        jumpToEnd()
        chatMenu("artifacts")
        XCTAssertTrue(element("artifacts.sheet").waitForExistence(timeout: 10), "the artifacts sheet did not open")
        pause(1.0)
        rotate(landscape: true)
        app.elements(withIdentifierPrefix: "artifacts.row.").firstMatch.tap()
        frames("landscape", duration: 3, interval: 0.5)
        rotate(landscape: false)
    }

    /// A document Quick Look draws (an RTF here), opened from the Files browser.
    func testQuickLookDocument() throws {
        launch()
        openChat("Audit pdf")
        chatMenu("files")
        XCTAssertTrue(element("files.sheet").waitForExistence(timeout: 10), "the files sheet did not open")
        pause(2.0)
        let row = app.elements(withIdentifierPrefix: "files.row.").matching(NSPredicate(format: "label CONTAINS 'note.rtf'")).firstMatch
        tap(row, "note.rtf")
        frames("quicklook", duration: 8, interval: 0.4)
    }

    func testPDF() throws {
        openArtifact(chat: "Audit pdf", name: "pdf")
    }

    func testCSV() throws {
        openArtifact(chat: "Audit csv table", name: "csv")
    }

    func testImage() throws {
        openArtifact(chat: "Audit image", name: "image")
    }

    func testCode() throws {
        openArtifact(chat: "Audit code file", name: "code")
    }

    func testPage() throws {
        openArtifact(chat: "Audit preview card", name: "page")
    }

    /// Opens the PDF, waits for it, goes back and opens it again: the second opening has no loader.
    func testPDFReopen() throws {
        openArtifact(chat: "Audit pdf", name: "reopen-first")
        pause(6)
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() }
        pause(0.8)
        let row = app.elements(withIdentifierPrefix: "artifacts.row.").firstMatch
        row.tap()
        frames("reopen-pdf", duration: 1.5, interval: 0.1)
    }
}
