import XCTest

/// Notifications pressed for real: the server's notification plugin sends the pushes (to a relay that hands them to
/// `simctl push` for this simulator), and the test drives SpringBoard like a user: leave the app, wait for the banner,
/// press the notification's button or tap it. What the server received is read back from the chat afterwards.
///
/// Needs the throwaway dashboard of `HERMES_UITEST_MUTATE_URL` running the notification plugin in relay mode against a
/// relay for this simulator, `approvals.mode: manual`, and `TEST_RUNNER_HERMES_UITEST_PUSH_TOKEN` (a fake token the Debug
/// app registers, a simulator never gets one). Skips without them.
@MainActor
class NotificationActionUITests: LiveUITestCase {
    override nonisolated class var mutates: Bool { true }
    override nonisolated class var needsManualApprovals: Bool { true }
    override nonisolated class var screenPrefix: String { "notif" }

    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard !UITestSupport.pushToken.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_HERMES_UITEST_PUSH_TOKEN to run the notification tests.")
        }
    }

    override func tearDown() async throws {
        if (testRun?.totalFailureCount ?? 0) > 0 { dumpSpringBoard("failure") }
        try await super.tearDown()
    }

    // MARK: Approval

    /// Allow Once pressed on the notification with the app away: the server runs the command.
    func testAllowOncePressedOnTheNotification() throws {
        try startAndLeave(sending: "approve docker please")
        let banner = try notification(containing: "Needs your approval")
        shot("approval-banner")
        try press("Allow Once", on: banner)
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { !self.exists(containing: "Needs your approval") }, "the answered notification goes"
        )
        reopenChat()
        // The note "Allowed once" is the card's own (an answer given outside the app leaves none): the turn went on and the
        // command ran (its tool row), which only happens when the server got the answer.
        XCTAssertTrue(app.staticTexts["Done."].waitForExistence(timeout: 60), "the server got the answer: the turn went on")
        XCTAssertFalse(app.element("chat.approval").exists, "and the card is gone")
        XCTAssertTrue(app.element("chat.tool").exists, "the command ran: its tool row is in the transcript")
        shot("approval-allowed")
    }

    func testDenyPressedOnTheNotification() throws {
        try startAndLeave(sending: "approve docker please")
        let banner = try notification(containing: "Needs your approval")
        try press("Deny", on: banner)
        reopenChat()
        XCTAssertTrue(app.staticTexts["Done."].waitForExistence(timeout: 60), "the server got the answer: the turn went on")
        XCTAssertFalse(app.element("chat.approval").exists, "and the card is gone")
        shot("approval-denied")
    }

    // MARK: Clarify

    /// The second numbered button of a question with three choices: Green.
    func testNumberedChoicePressedOnTheNotification() throws {
        try startAndLeave(sending: "clarify please")
        let banner = try notification(containing: "Which colour should the landscape be?")
        shot("clarify-choices-banner")
        try press("2", on: banner)
        reopenChat()
        XCTAssertTrue(app.staticTexts["Thanks, noted."].waitForExistence(timeout: 60), "the server got the answer: the turn went on")
        XCTAssertFalse(app.element("chat.clarify").exists, "and the card is gone")
        shot("clarify-choices-answered")
    }

    /// An open-ended question: a long press opens the notification with its text field (the one text action).
    func testTypedReplyToTheNotification() throws {
        try startAndLeave(sending: "clarify typed please")
        let banner = try notification(containing: "What should the landscape page be called?")
        let textField = springboard.textFields.firstMatch
        let textView = springboard.textViews.firstMatch
        for _ in 0..<3 where !textField.exists && !textView.exists {
            banner.press(forDuration: 1.2)
            _ = textField.waitForExistence(timeout: 4)
        }
        dumpSpringBoard("typed-expanded")
        let field = textField.exists ? textField : textView
        XCTAssertTrue(field.exists, "the notification shows a text field")
        field.typeText("Dusk")
        shot("clarify-typed-field")
        springboard.buttons["Send"].tap()
        reopenChat()
        XCTAssertTrue(app.staticTexts["Thanks, noted."].waitForExistence(timeout: 60), "the server got the answer: the turn went on")
        XCTAssertFalse(app.element("chat.clarify").exists, "and the card is gone")
        shot("clarify-typed-answered")
    }

    // MARK: Finished replies and taps

    /// A reply that finishes while the user is on the chat list (the app is open): the banner shows in the app, and a tap
    /// opens that chat.
    func testFinishedReplyWhileAwayFromTheChatAndATapOpensIt() throws {
        _ = try launchOnTestServer()
        try enableNotifications()
        startChat(sending: "slow reply please")
        XCTAssertTrue(app.buttons["composer.stop"].waitForExistence(timeout: 20), "the turn runs")
        goBack()
        let banner = try notification(containing: "Hermes", timeout: 180)
        shot("finished-banner")
        banner.tap()
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 15), "the tap opened the chat")
        shot("finished-tap-opened-chat")
    }

    /// The same with the app in the background (Home): the tap launches it into the chat.
    func testATapOnAnApprovalFromTheBackgroundOpensTheChat() throws {
        try startAndLeave(sending: "approve docker please")
        let banner = try notification(containing: "Needs your approval")
        banner.tap()
        XCTAssertTrue(app.element("chat.approval").waitForExistence(timeout: 20), "the tap opened the chat with its card")
        shot("approval-tap-opened-chat")
    }

    // MARK: The user leaves right after a request arrived for the chat in front

    /// A push for an approval reaches the app while its chat is open (the plugin could not know yet: the phone's lease
    /// said another chat, or the id of a new chat was not announced), so the app does not show it. The user then leaves
    /// a moment later: the alert must be there, not lost.
    func testAnApprovalSwallowedForTheOpenChatIsPostedAgainWhenTheUserLeaves() async throws {
        try XCTSkipIf(UITestSupport.relayURL.isEmpty, "Set TEST_RUNNER_HERMES_UITEST_RELAY_URL and _SECRET.")
        _ = try launchOnTestServer()
        try enableNotifications()
        startChat(sending: "hello")
        XCTAssertTrue(app.buttons["composer.dictate"].waitForExistence(timeout: 60), "the turn finishes")
        goBack()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS[c] 'hello'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the chat is in the list")
        let session = String(row.identifier.dropFirst("chat.row.".count))
        row.tap()
        let composer = app.element("composer.text")
        XCTAssertTrue(composer.waitForExistence(timeout: 20))
        composer.tap()
        composer.typeText("approve docker please")
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.element("chat.approval").waitForExistence(timeout: 60), "the approval waits in the open chat")

        try await push(approvalFor: session)
        XCTAssertFalse(
            UITestSupport.waitUntil(timeout: 5) { self.exists(containing: "Needs your approval") },
            "the app is open on that chat: nothing is shown"
        )
        XCUIDevice.shared.press(.home)
        let banner = try notification(containing: "Needs your approval")
        shot("swallowed-then-left")
        XCTAssertTrue(banner.exists)
    }

    // MARK: Events the test host fires while the test waits

    /// A scheduled job ran (finished or failed: the host runs `hermes cron run <id>` and `hermes cron tick` for the throwaway
    /// home once the app is away): the tap opens the job's page.
    func testATapOnAScheduledJobNotificationOpensTheJob() throws {
        try XCTSkipUnless(UITestSupport.hostFiresEvents, "Set TEST_RUNNER_HERMES_UITEST_HOST_EVENTS=1 and run a job meanwhile.")
        _ = try launchOnTestServer()
        try enableNotifications()
        XCUIDevice.shared.press(.home)
        let banner = try notification(containing: "Scheduled job", timeout: 300)
        shot("schedule-banner")
        banner.tap()
        XCTAssertTrue(app.element("cron.detail").waitForExistence(timeout: 20), "the tap opened the job's page")
        shot("schedule-tap-opened-job")
    }

    /// A bot said something in a group chat (the host sends a message to the room once the app is away): the tap opens it.
    func testATapOnAGroupChatNotificationOpensTheRoom() throws {
        try XCTSkipUnless(UITestSupport.hostFiresEvents, "Set TEST_RUNNER_HERMES_UITEST_HOST_EVENTS=1 and message a room meanwhile.")
        _ = try launchOnTestServer()
        try enableNotifications()
        XCUIDevice.shared.press(.home)
        let banner = try notification(containing: "Group chat", timeout: 300)
        shot("room-banner")
        banner.tap()
        XCTAssertTrue(app.element("room.composer").waitForExistence(timeout: 20), "the tap opened the group chat")
        shot("room-tap-opened-room")
    }

    // MARK: Helpers

    /// What the plugin sends for an approval, handed to the relay as the plugin would (`simctl push` shows it).
    func push(approvalFor session: String) async throws {
        let alert: [String: Any] = [
            "title": "approve docker please", "subtitle": "Needs your approval", "body": "docker restart/stop/kill (container lifecycle)",
        ]
        let aps: [String: Any] = [
            "alert": alert, "sound": "default", "category": "hermes.approval", "interruption-level": "time-sensitive", "thread-id": session,
        ]
        let hermes: [String: Any] = [
            "event": "needs_input", "session": session, "url": "hermes://chat?session=\(session)", "kind": "approval", "request": "call_0",
        ]
        let envelope: [String: Any] = [
            "device_token": "x", "environment": "sandbox", "topic": "xyz.kuvshynov.hermes", "push_type": "alert", "priority": 10,
            "payload": ["aps": aps, "hermes": hermes],
        ]
        var request = URLRequest(url: try XCTUnwrap(URL(string: UITestSupport.relayURL)))
        request.httpMethod = "POST"
        request.setValue("Bearer \(UITestSupport.relaySecret)", forHTTPHeaderField: "authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: envelope)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "the relay took the push")
    }

    /// Scrolls Settings until `element` is well inside the screen (an element at the very bottom exists but takes no tap).
    private func scrollIntoView(_ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.frame.maxY < app.frame.height - 140) { app.swipeUp() }
    }

    /// Turns notifications on from Settings (the system prompt is answered), then waits for the server to know the device.
    func enableNotifications() throws {
        app.selectTab("settings")
        let status = app.element("settings.notifications.status")
        scrollIntoView(status)
        XCTAssertTrue(status.waitForExistence(timeout: 20), "Settings has a Notifications section: the server's plugin must be installed")
        let turnOn = app.buttons["settings.notifications.turnOn"]
        // A tap right after the screen appeared can be swallowed: ask again while the row still offers "Turn On".
        var isOn = false
        for _ in 0..<3 where !isOn {
            if turnOn.waitForExistence(timeout: 5) {
                turnOn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let allow = springboard.alerts.buttons["Allow"]
                if allow.waitForExistence(timeout: 10) { allow.tap() }
            }
            isOn = status.staticTexts["On"].waitForExistence(timeout: 10)
        }
        if !isOn {
            shot("notifications-not-on")
            dumpSpringBoard("notifications-not-on")
        }
        XCTAssertTrue(isOn, "notifications are on: \(status.debugDescription)")
        // A Live Activity says the same as the notification and has an Allow Once of its own: the buttons pressed here must be
        // the notification's, so the activities are off (the plugin leaves its alert out for a device that gets the notification).
        let liveActivities = app.element("settings.liveActivities")
        scrollIntoView(liveActivities)
        if liveActivities.exists, "\(liveActivities.value ?? "")" != "0" {
            liveActivities.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        // The registration and the foreground lease go out right after.
        _ = UITestSupport.waitUntil(timeout: 4) { false }
        app.selectTab("chats")
    }

    /// Signs in, turns notifications on, sends `prompt` in a new chat and goes Home (the moment a user leaves).
    func startAndLeave(sending prompt: String) throws {
        let app = try launchOnTestServer()
        try enableNotifications()
        startChat(sending: prompt)
        XCUIDevice.shared.press(.home)
    }

    /// Back to the app, on the chat the turn runs in.
    func reopenChat() {
        app.activate()
        XCTAssertTrue(app.element("composer.text").waitForExistence(timeout: 20), "the app is back on the chat")
    }

    /// A notification's own elements (banner, notification center row), not a Live Activity's card that says the same.
    private func labelPredicate(_ text: String) -> NSPredicate {
        NSPredicate(format: "label CONTAINS[c] %@ AND (identifier BEGINSWITH 'Notification' OR identifier BEGINSWITH 'ShortLook')", text)
    }

    func exists(containing text: String) -> Bool {
        springboard.descendants(matching: .any).matching(labelPredicate(text)).firstMatch.exists
    }

    /// The notification (banner, or its row in the notification center) whose text contains `text`.
    func notification(containing text: String, timeout: TimeInterval = 40) throws -> XCUIElement {
        let query = springboard.descendants(matching: .any).matching(labelPredicate(text))
        var found = query.firstMatch
        let seen = UITestSupport.waitUntil(timeout: timeout) { found.exists }
        if !seen {
            // The banner is gone after a few seconds: the notification center keeps it.
            openNotificationCenter()
            found = query.firstMatch
        }
        guard found.waitForExistence(timeout: 10) else {
            dumpSpringBoard("no-notification")
            XCTFail("no notification containing \"\(text)\" appeared")
            throw XCTSkip("no notification")
        }
        return found
    }

    func openNotificationCenter() {
        let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.0))
        start.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7)))
    }

    /// Reveals a notification's buttons (a long press) and presses one.
    func press(_ title: String, on notification: XCUIElement) throws {
        let button = springboard.buttons[title].firstMatch
        for _ in 0..<3 where !button.exists {
            notification.press(forDuration: 1.2)
            _ = button.waitForExistence(timeout: 3)
        }
        dumpSpringBoard("expanded-\(title)")
        guard button.exists else {
            dumpSpringBoard("no-button-\(title)")
            XCTFail("the notification offers no \"\(title)\" button")
            throw XCTSkip("no button")
        }
        button.tap()
    }

    func dumpSpringBoard(_ name: String) {
        let directory = UITestSupport.screens
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? springboard.debugDescription.write(toFile: "\(directory)/notif-sb-\(name).txt", atomically: true, encoding: .utf8)
        shot("sb-\(name)")
    }
}
