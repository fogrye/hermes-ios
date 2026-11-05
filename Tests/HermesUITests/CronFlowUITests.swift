import XCTest

/// Scheduled tab against a live dashboard: create (preset and custom, with a bad schedule), edit, pause / resume, run now
/// with its history and transcript, delete.
///
/// It creates, runs and deletes jobs, so it only runs when `HERMES_UITEST_MUTATE=1` (`TEST_RUNNER_HERMES_UITEST_MUTATE=1`
/// with xcodebuild) is set. Point it at an isolated dashboard, never at one whose jobs matter. Screenshots of each step go
/// to `HERMES_UITEST_SCREENS` (default `/tmp/hermes-ios/screens`) as `cron-ui-NN-<step>.png`.
@MainActor
final class CronFlowUITests: XCTestCase {
    private var app = XCUIApplication()
    private var shots = 0
    private let screens = ProcessInfo.processInfo.environment["HERMES_UITEST_SCREENS"] ?? "/tmp/hermes-ios/screens"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try UITestSupport.requireLiveDashboard()
        guard ProcessInfo.processInfo.environment["HERMES_UITEST_MUTATE"] == "1" else {
            throw XCTSkip("Creates, runs and deletes cron jobs: set HERMES_UITEST_MUTATE=1 and point it at an isolated dashboard.")
        }
    }

    private func shot(_ name: String) {
        shots += 1
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? FileManager.default.createDirectory(atPath: screens, withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: String(format: "%@/cron-ui-%02d-%@.png", screens, shots, name)))
    }

    private func tap(_ id: String, wait: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.element(id)
        XCTAssertTrue(element.waitForExistence(timeout: wait), "\(id) missing", file: file, line: line)
        element.tap()
    }

    private func type(_ text: String, into id: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.element(id)
        XCTAssertTrue(field.waitForExistence(timeout: 10), "\(id) missing", file: file, line: line)
        field.tap()
        field.typeText(text)
    }

    /// Picks `option` from the menu of a Picker row.
    private func choose(_ option: String, in id: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(id)
        let item = app.buttons[option].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "menu item \(option) missing", file: file, line: line)
        item.tap()
    }

    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists { back.tap() }
    }

    /// Waits until the element's label (a row of label and value reads as one element) contains `text`.
    private func expect(_ id: String, contains text: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.element(id)
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(id) missing", file: file, line: line)
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { element.label.contains(text) }, "\(id) lacks \(text)", file: file, line: line)
    }

    private func row(named name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'cron.row.' AND label CONTAINS %@", name))
            .firstMatch
    }

    // swiftlint:disable:next function_body_length
    func testCreateEditPauseRunAndDeleteAJob() {
        app = UITestSupport.launchOnTestServer()
        let stamp = String(Int(Date().timeIntervalSince1970) % 100_000)
        let name = "UITest job \(stamp)"
        let renamed = "UITest renamed \(stamp)"

        app.selectTab("scheduled")
        XCTAssertTrue(
            app.element("cron.list").waitForExistence(timeout: 20) || app.element("cron.empty").waitForExistence(timeout: 5),
            "the Scheduled tab shows neither jobs nor the empty state"
        )
        shot("scheduled-start")

        // Create from a preset: Weekdays at the default time.
        tap("cron.new")
        XCTAssertTrue(app.element("cron.editor").waitForExistence(timeout: 10))
        shot("editor-new")
        type(name, into: "cron.editor.name")
        type("Reply with the single word OK.", into: "cron.editor.prompt")
        choose("Weekdays", in: "cron.editor.frequency")
        shot("editor-filled")
        tap("cron.editor.save")
        XCTAssertTrue(row(named: name).waitForExistence(timeout: 15), "the new job is not in the list")
        XCTAssertTrue(app.staticTexts["Weekdays at 9:00"].waitForExistence(timeout: 5), "preset schedule not humanised")
        shot("created")

        // A schedule the server refuses stays under the field and keeps the sheet open.
        tap("cron.new")
        type("Another job", into: "cron.editor.name")
        type("x", into: "cron.editor.prompt")
        choose("Custom", in: "cron.editor.frequency")
        type("not a schedule", into: "cron.editor.custom")
        tap("cron.editor.save")
        XCTAssertTrue(app.element("cron.editor.scheduleProblem").waitForExistence(timeout: 10), "schedule problem missing")
        XCTAssertTrue(app.element("cron.editor").exists, "the sheet must stay open")
        shot("editor-bad-schedule")
        tap("cron.editor.cancel")

        // Validation: an empty prompt.
        tap("cron.new")
        tap("cron.editor.save")
        XCTAssertTrue(app.element("cron.editor.promptProblem").waitForExistence(timeout: 5), "prompt problem missing")
        tap("cron.editor.cancel")

        // Open the job.
        row(named: name).tap()
        XCTAssertTrue(app.element("cron.detail").waitForExistence(timeout: 10))
        shot("detail")

        // Edit: rename and switch to hourly.
        tap("cron.detail.edit")
        let nameField = app.element("cron.editor.name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 10))
        nameField.tap()
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: name.count + 2))
        nameField.typeText(renamed)
        choose("Hourly", in: "cron.editor.frequency")
        tap("cron.editor.save")
        XCTAssertTrue(app.navigationBars[renamed].waitForExistence(timeout: 10), "rename did not reach the detail title")
        expect("cron.detail.schedule", contains: "Hourly")
        shot("edited")

        // Pause and resume.
        tap("cron.detail.pause")
        expect("cron.detail.state", contains: "Paused")
        shot("paused")
        tap("cron.detail.pause")
        expect("cron.detail.state", contains: "Scheduled")

        // Run now: it shows running with a cancel, then a run in the history that opens as a transcript.
        tap("cron.detail.runNow")
        XCTAssertTrue(app.element("cron.detail.running").waitForExistence(timeout: 10), "running state missing")
        XCTAssertTrue(app.element("cron.detail.cancel").exists)
        shot("running")
        let run = app.elements(withIdentifierPrefix: "cron.run.").firstMatch
        // The list is lazy: scroll until the history section is on screen.
        for _ in 0..<4 where !run.exists { app.swipeUp() }
        XCTAssertTrue(run.waitForExistence(timeout: 60), "the run never showed up in the history")
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 120) { run.label.contains("Completed") }, "the run did not complete")
        shot("run-finished")
        run.tap()
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 20), "the run's transcript did not open")
        shot("run-transcript")
        goBack()
        XCTAssertTrue(app.element("cron.detail").waitForExistence(timeout: 10))

        // Delete with confirmation.
        tap("cron.detail.delete")
        shot("delete-confirm")
        let confirm = app.buttons.matching(identifier: "cron.delete.confirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "delete confirmation missing")
        confirm.tap()
        XCTAssertTrue(app.element("cron.detail").waitForNonExistence(timeout: 10), "the detail should close after deleting")
        XCTAssertFalse(row(named: renamed).waitForExistence(timeout: 3), "the deleted job is still listed")
    }
}
