import XCTest

/// The performance baselines the nightly records (`scripts/perf.sh`, the `perf` job of `nightly.yml`): cold launch, scrolling
/// the chat list and a long transcript, and the memory and CPU of opening a chat. Nothing here asserts a number: a simulator's
/// timings are noisy, so the tests only measure, and `scripts/ci/perf-summary.py` reads the values out of the result bundle
/// and lays the nights side by side.
///
/// The tests run against the app as it ships (Release, no test hooks): the Debug-only launch hook does not exist there, so the
/// first launch signs in through the login screen ("Use a session token": the audit stack's public URL does not resolve on
/// this Mac, so its password sign-in cannot keep a session) and every later launch finds the account in the Keychain (which is
/// what a real launch does). The data is seeded by `scripts/perf.sh` (30 short chats, a four-turn "huge" chat and a
/// short one on top of them); the tests refuse to measure a list or a transcript that is not there.
///
/// Environment (the script forwards it as `TEST_RUNNER_…`): `HERMES_AUDIT_SERVER` and `HERMES_AUDIT_TOKEN` (`AuditCase`).
///
/// A measured block holds only the thing being measured: everything that prepares an iteration (popping back to the list)
/// runs before `startMeasuring()`, and the first iteration of every `measure` is a warm-up XCTest discards.
@MainActor
final class PerfTests: AuditCase {
    /// The titles `scripts/perf.sh` gives the two chats the tests open.
    private static let hugeTitle = "Perf huge transcript"
    private static let shortTitle = "Perf short hello"

    // MARK: Launch

    /// From a terminated process to the first frame of the signed-in app.
    func testLaunchToFirstFrame() {
        launchSignedIn()
        measureLaunch(XCTApplicationLaunchMetric())
    }

    /// From a terminated process until the main thread takes input, and the chat list is on screen.
    func testLaunchToResponsive() {
        launchSignedIn()
        measureLaunch(XCTApplicationLaunchMetric(waitUntilResponsive: true))
    }

    private func measureLaunch(_ metric: any XCTMetric) {
        let options = XCTMeasureOptions()
        options.iterationCount = 10
        measure(metrics: [metric], options: options) {
            app.launch()
            XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the launch did not reach the chat list")
        }
    }

    // MARK: Scrolling

    /// Flicks through the chat list (30 seeded chats and the two the open tests use): down, and back up.
    func testScrollChatList() {
        launchSignedIn()
        let list = element("chats.list")
        XCTAssertTrue(chatRow(Self.shortTitle).waitForExistence(timeout: 20), "the seeded chats are missing: run scripts/perf.sh")
        measureScrolling(in: list)
    }

    /// Flicks through a transcript of four long answers (about thirty screens): to its top, and back to the end.
    func testScrollLongTranscript() {
        launchSignedIn()
        openChat(titled: Self.hugeTitle)
        let transcript = element("chat.transcript")
        // A chat opens at its end: the first flicks drag down (towards the top of the page), the last ones come back.
        measureScrolling(in: transcript, towardsEndFirst: false)
    }

    /// `towardsEndFirst`: the first flicks drag up, moving the content towards its end (a list opens at its top, a transcript
    /// at its end).
    private func measureScrolling(in target: XCUIElement, towardsEndFirst: Bool = true) {
        let metrics: [any XCTMetric] = [
            // The simulator reports no hitch metrics (`XCTHitchMetric` measured nothing there), only this signpost's duration.
            XCTOSSignpostMetric.scrollingAndDecelerationMetric,
        ]
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: metrics, options: options) {
            pause(1.0)
            startMeasuring()
            // Every flick is followed by the wait for its deceleration to end, so each one is measured whole. The same
            // number of flicks both ways brings the screen back to where the iteration began.
            for direction in [towardsEndFirst, !towardsEndFirst] {
                for _ in 0..<2 {
                    flick(up: direction, in: target)
                    pause(1.2)
                }
            }
            stopMeasuring()
        }
    }

    /// One drag of the reader's finger, as fast as a flick: no pause and no hold, so nothing but the gesture and the scroll it
    /// starts is measured.
    private func flick(up: Bool, in target: XCUIElement) {
        let from = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.8 : 0.2))
        let to = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.2 : 0.8))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
    }

    // MARK: Opening a chat

    /// Memory and CPU of opening a one-turn chat from the list.
    func testOpenShortChat() {
        launchSignedIn()
        measureOpening(chatTitled: Self.shortTitle)
    }

    /// Memory and CPU of opening the chat with four long answers: its transcript is laid out down to the end.
    func testOpenHugeChat() {
        launchSignedIn()
        measureOpening(chatTitled: Self.hugeTitle)
    }

    private func measureOpening(chatTitled title: String) {
        let metrics: [any XCTMetric] = [XCTMemoryMetric(application: app), XCTCPUMetric(application: app)]
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: metrics, options: options) {
            popToRoot("chats.list")
            let row = chatRow(title)
            XCTAssertTrue(row.waitForExistence(timeout: 20), "the chat '\(title)' is missing: run scripts/perf.sh")
            if !row.isHittable { _ = UITestSupport.waitUntil(timeout: 5) { row.isHittable } }
            startMeasuring()
            row.tap()
            XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 20), "the chat '\(title)' did not open")
            // The transcript lays out and settles on its end (the restore of the reader's place) after the push.
            pause(2.0)
            stopMeasuring()
        }
    }

    // MARK: Helpers

    /// Launches the app, signing in through the login screen when no account is stored yet (the first launch of a run).
    private func launchSignedIn() {
        app = XCUIApplication()
        // A Debug build pre-fills the login URL from this; a Release build ignores it.
        app.launchEnvironment["HERMES_UITEST_SERVER"] = Self.server
        app.launch()
        if element("chats.list").waitForExistence(timeout: 20) { return }
        let url = app.textFields["login.url"]
        XCTAssertTrue(url.waitForExistence(timeout: 20), "neither the chat list nor the login screen showed")
        let host = URL(string: Self.server)?.host() ?? Self.server
        if (url.value as? String)?.contains(host) != true {
            url.tap()
            url.typeText(Self.server)
        }
        // The sign-in methods show once the address is detected; the token section is always among them.
        let toggle = element("login.tokenToggle")
        if !toggle.waitForExistence(timeout: 15) { tapIfPresent(app.buttons["login.continue"], timeout: 2) }
        tap(toggle, "the session token toggle", timeout: 30)
        let field = app.secureTextFields["login.tokenField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the token field is missing")
        field.tap()
        // Return is the field's Go key: it signs in.
        field.typeText(Self.token + "\n")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 60), "the sign-in did not reach the chat list")
        // The chats arrive with the first load; a measurement must not start while the list is still filling in.
        pause(3.0)
    }

    private func chatRow(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS %@", title)).firstMatch
    }

    private func openChat(titled title: String) {
        let row = chatRow(title)
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the chat '\(title)' is missing: run scripts/perf.sh")
        tap(row, "the chat '\(title)'")
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 20), "the chat '\(title)' did not open")
        pause(2.0)
    }
}
