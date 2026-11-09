import XCTest

/// Schedules tab against the throwaway mutation dashboard: create (preset and custom, with a bad schedule), edit,
/// pause / resume, run now with its history and transcript, delete.
///
/// It creates, runs and deletes jobs, so it only runs with `HERMES_UITEST_MUTATE_URL` set. Screenshots of each step go
/// to `HERMES_UITEST_SCREENS` (default `/tmp/hermes-ios/screens`) as `cron-ui-NN-<step>.png`.
@MainActor
class CronFlowUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }
    override nonisolated class var screenPrefix: String { "cron-ui" }

    private static let namePrefix = "UITest "
    private var jobName = ""
    private var renamed = ""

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

    /// Deletes every job a run of this class created (they all start with `namePrefix`); a job that is not listed is fine.
    private func deleteLeftoverJobs() {
        app.selectTab("scheduled")
        while row(named: Self.namePrefix).waitForExistence(timeout: 5) {
            row(named: Self.namePrefix).tap()
            guard app.element("cron.detail.delete").waitForExistence(timeout: 10) else { return }
            tap("cron.detail.delete")
            _ = app.element("cron.detail").waitForNonExistence(timeout: 10)
            // The toast ends, and the server is asked, before the next row is looked for.
            _ = app.element("undo.toast").waitForNonExistence(timeout: 15)
        }
    }

    func testCreateEditPauseRunAndDeleteAJob() throws {
        try launchOnTestServer()
        let stamp = String(Int(Date().timeIntervalSince1970) % 100_000)
        jobName = "\(Self.namePrefix)job \(stamp)"
        renamed = "\(Self.namePrefix)renamed \(stamp)"
        // A failing run removes what it created.
        addTeardownBlock { @MainActor in
            if (self.testRun?.totalFailureCount ?? 0) > 0 { self.deleteLeftoverJobs() }
        }

        app.selectTab("scheduled")
        XCTAssertTrue(
            app.element("cron.list").waitForExistence(timeout: 20) || app.element("cron.empty").waitForExistence(timeout: 5),
            "the Schedules tab shows neither jobs nor the empty state"
        )
        shot("scheduled-start")

        createFromPreset()
        rejectBadInput()
        openAndEdit()
        pauseAndResume()
        runNowAndOpenTranscript()
        deleteAndWaitForTheServer()
    }

    // MARK: Steps

    /// Create from a preset: Weekdays at the default time.
    private func createFromPreset() {
        tap("cron.new")
        XCTAssertTrue(app.element("cron.editor").waitForExistence(timeout: 10))
        shot("editor-new")
        type(jobName, into: "cron.editor.name")
        type("Reply with the single word OK.", into: "cron.editor.prompt")
        choose("Weekdays", in: "cron.editor.frequency")
        shot("editor-filled")
        tap("cron.editor.save")
        XCTAssertTrue(row(named: jobName).waitForExistence(timeout: 15), "the new job is not in the list")
        XCTAssertTrue(app.staticTexts["Weekdays at 9:00"].waitForExistence(timeout: 5), "preset schedule not humanised")
        shot("created")
    }

    /// A schedule the server refuses stays under the field and keeps the sheet open; an empty prompt is refused locally.
    private func rejectBadInput() {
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

        tap("cron.new")
        tap("cron.editor.save")
        XCTAssertTrue(app.element("cron.editor.promptProblem").waitForExistence(timeout: 5), "prompt problem missing")
        tap("cron.editor.cancel")
    }

    /// Open the job, rename it and switch to hourly.
    private func openAndEdit() {
        row(named: jobName).tap()
        XCTAssertTrue(app.element("cron.detail").waitForExistence(timeout: 10))
        shot("detail")

        tap("cron.detail.edit")
        let nameField = app.element("cron.editor.name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 10))
        nameField.tap()
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: jobName.count + 2))
        nameField.typeText(renamed)
        choose("Hourly", in: "cron.editor.frequency")
        tap("cron.editor.save")
        XCTAssertTrue(app.navigationBars[renamed].waitForExistence(timeout: 10), "rename did not reach the detail title")
        expect("cron.detail.schedule", contains: "Hourly")
        shot("edited")
    }

    private func pauseAndResume() {
        tap("cron.detail.pause")
        expect("cron.detail.state", contains: "Paused")
        shot("paused")
        tap("cron.detail.pause")
        expect("cron.detail.state", contains: "Scheduled")
    }

    /// Run now: it shows running with a cancel, then a run in the history that opens as a transcript.
    private func runNowAndOpenTranscript() {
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
    }

    /// Delete has no confirmation: the page closes, the list offers the job back, and the server is asked when the toast ends.
    private func deleteAndWaitForTheServer() {
        tap("cron.detail.delete")
        XCTAssertTrue(app.element("cron.detail").waitForNonExistence(timeout: 10), "the detail should close after deleting")
        XCTAssertTrue(app.element("undo.toast").waitForExistence(timeout: 5), "the undo toast is missing")
        shot("delete-undo")
        XCTAssertFalse(row(named: renamed).exists, "the deleted job is still listed")
        XCTAssertTrue(app.element("undo.toast").waitForNonExistence(timeout: 15), "the undo toast never ended")
        XCTAssertFalse(row(named: renamed).waitForExistence(timeout: 3), "the deleted job came back")
    }
}
