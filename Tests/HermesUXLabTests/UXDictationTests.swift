// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Voice-note dictation (the microphone button): the recording bar swaps in and out of the composer row in one motion (the
/// same one voice mode uses), the transcript lands in the field, and nothing around moves. A scripted voice note
/// (`HERMES_UITEST_DICTATION`, Debug builds) stands in for speech and the microphone; builds without it record for real.
@MainActor
final class UXDictationTests: UXCase {
    /// Launches signed in with a clean slate. The Chats list shows its landmark only when it has rows, so the lab's second
    /// client makes one chat first (an empty list would never show `chats.list`).
    private func startDictating(_ lines: [String]) {
        _ = fixtureChat("dictation")
        if let data = try? JSONEncoder().encode(lines), let json = String(data: data, encoding: .utf8) {
            extraLaunchEnvironment["HERMES_UITEST_DICTATION"] = json
        }
    }

    private var dictateButton: XCUIElement { app.buttons["composer.dictate"] }

    /// The composer's controls whose places must not change while the bar is up and after it has gone.
    private func anchors() -> [String: CGRect] {
        guard let tree = tree() else { return [:] }
        var frames: [String: CGRect] = [:]
        for id in ["composer.attach", "composer.text", "composer.voice"] {
            if let node = tree.first(id) { frames[id] = node.frame }
        }
        return frames
    }

    private func checkSamePlaces(_ before: [String: CGRect], _ after: [String: CGRect], _ when: String) {
        for (id, frame) in before {
            guard let now = after[id] else {
                finding("layout", "\(id) is missing \(when)")
                continue
            }
            if abs(now.minX - frame.minX) > 1.5 || abs(now.minY - frame.minY) > 1.5 || abs(now.width - frame.width) > 1.5 {
                finding("layout", "\(id) moved \(when): \(frame) -> \(now)")
            }
        }
    }

    /// Dictate, let the bar run, then Done: the words land in the field, never sent; the composer is where it was.
    private func runRecordThenDone(_ words: String, landscape: Bool) throws {
        startIfNeeded()
        startNewChat()
        before()
        if landscape { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(dictateButton.appears(10), "no dictate button in the idle composer")
        pause(1)
        let idle = anchors()

        dictateButton.tap()
        XCTAssertTrue(element("composer.recording").appears(10), "the recording bar did not replace the field row")
        pause(2.2)
        shot("recording")
        var heights: [CGFloat] = []
        for _ in 0..<4 {
            if let bar = tree()?.first("composer.recording") { heights.append(bar.frame.height) }
            pause(0.25)
        }
        if let low = heights.min(), let high = heights.max(), high - low > 1 {
            finding("layout", "the recording bar changed height while recording: \(low) … \(high)")
        }
        let elapsed = element("composer.record.elapsed")
        if elapsed.exists, !(elapsed.label.contains("seconds")) { finding("a11y", "the recording timer's label is \(elapsed.label)") }

        app.buttons["composer.record.done"].tap()
        XCTAssertTrue(wait(20) { !self.element("composer.recording").exists && !self.element("composer.transcribing").exists }, "the bar never went away after Done")
        // With words in the field the primary button is Send (it was the microphone).
        XCTAssertTrue(sendButton.appears(10), "the composer did not come back with the dictated words")
        pause(1)
        let value = (composerField.value as? String) ?? ""
        if !value.contains(words) { finding("dictation", "the transcript is not in the field: \(value)") }
        if tree()?.userBubbles.isEmpty == false { finding("dictation", "dictation sent the message by itself") }
        shot("dictated")
        // The field now holds text, so only the controls that stay put are compared (the send button replaces the microphone).
        // The dictated words focus the field (as an inserted suggestion does), so the keyboard comes up and the whole composer
        // rides on it: the controls keep their places relative to one another, shifted by one common vertical offset.
        let after = anchors()
        let shift = (after["composer.attach"]?.minY ?? 0) - (idle["composer.attach"]?.minY ?? 0)
        let lifted = after.mapValues { $0.offsetBy(dx: 0, dy: -shift) }
        checkSamePlaces(idle.filter { $0.key != "composer.text" }, lifted, "after dictation")
        if let was = idle["composer.text"], let now = after["composer.text"], abs(was.minX - now.minX) > 1.5 || abs(was.width - now.width) > 1.5 {
            finding("layout", "the field changed width after dictation: \(was) -> \(now)")
        }
        checkChatScreen("after dictation")
    }

    /// Dictate and cancel, twice in a row (the second while the first has barely closed): the field is where it was each time.
    private func runOpenAndCancel(_ words: String, landscape: Bool) throws {
        startIfNeeded()
        startNewChat()
        before()
        if landscape { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(dictateButton.appears(10), "no dictate button in the idle composer")
        pause(1)
        let idle = anchors()

        for round in 1...2 {
            dictateButton.tap()
            XCTAssertTrue(element("composer.recording").appears(10), "round \(round): the recording bar did not appear")
            pause(1.5)
            if round == 1 { shot("recording") }
            app.buttons["composer.record.cancel"].tap()
            if round == 1 {
                XCTAssertTrue(wait(10) { !self.element("composer.recording").exists }, "the recording bar never went away after Cancel")
            }
            XCTAssertTrue(dictateButton.appears(10), "round \(round): the idle composer did not come back")
            pause(1)
            checkSamePlaces(idle, anchors(), "after cancelling recording \(round)")
        }
        let value = (composerField.value as? String) ?? ""
        if value.contains(words) { finding("dictation", "a cancelled recording left its transcript in the field: \(value)") }
        shot("cancelled")
        checkChatScreen("after cancelled dictation")
        checkIdle("after cancelled dictation")
    }

    /// One launch for both: a cancelled recording transcribes nothing, so the script's one line is still there to record.
    private func dictate(suffix: String, landscape: Bool) throws {
        let words = marker("dictated words")
        startDictating([words])
        try step("openAndCancel\(suffix)") { try runOpenAndCancel(words, landscape: landscape) }
        try step("recordThenDone\(suffix)") { try runRecordThenDone(words, landscape: landscape) }
    }

    func testCancelThenRecord() throws {
        try dictate(suffix: "", landscape: false)
    }

    func testCancelThenRecordInLandscape() throws {
        try dictate(suffix: "InLandscape", landscape: true)
    }
}
// swiftlint:enable line_length
