// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Driving the chat screen quickly and sloppily, the way a hurried thumb does.
extension UXCase {
    // MARK: Elements

    var composerField: XCUIElement { app.element("composer.text") }
    var stopButton: XCUIElement { app.buttons["composer.stop"] }
    var sendButton: XCUIElement { app.buttons["composer.send"] }
    /// The "Add to Queue" item of Send's long-press menu (there only while that menu is open).
    var queueItem: XCUIElement { app.buttons["composer.addToQueue"] }
    var isRunning: Bool { stopButton.exists }

    /// Waits for a condition on the run loop without sleeping blindly.
    @discardableResult
    func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool { UITestSupport.waitUntil(timeout: timeout, condition) }

    /// `wait` for something the *app itself* has to do first (reconnect, re-attach, leave for the sign-in screen), asking once every
    /// `interval` seconds instead of back to back. Every question about the screen is an accessibility snapshot that the app's main
    /// thread has to serve; `wait` asks again 0.1 s after each answer, which on a loaded runner leaves the main actor, where the
    /// app does that work, little else to run (the CI `app.log` of `authExpiryMidSession`: the main thread logged 1,200 to 2,000
    /// lines a second of snapshot work while the sign-out detection that follows the refused socket waited ten seconds to start).
    @discardableResult
    func waitPaced(_ timeout: TimeInterval, every interval: TimeInterval = 1.5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            pause(interval)
        }
        return true
    }

    func waitRunning(_ timeout: TimeInterval = 20) -> Bool { wait(timeout) { self.stopButton.exists } }

    /// Idle: no Stop button (the turn ended), no status line (it shows from the moment a message goes out, seconds before the
    /// server starts the turn and Stop appears on a loaded runner: "idle" was read in that gap) and no message still waiting to be
    /// sent (the outbox sends it once the connection is back, and its turn starts then), then a moment for the reconcile with the
    /// stored history.
    ///
    /// Asks in one snapshot, twice a second: two queries back to back were two snapshots each time, all served by the main thread
    /// that has to end the turn (a third of the lab's time on CI went into queries like these).
    func waitIdle(_ timeout: TimeInterval = 90, settle: TimeInterval = 2.5) -> Bool {
        let quiet = { self.tree().map { !$0.exists("composer.stop") && !$0.exists("chat.status") && !$0.exists("chat.delivery.waiting") } ?? false }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let ok = waitPaced(max(1, deadline.timeIntervalSinceNow), every: 0.5, quiet)
            pause(settle)
            if !ok || quiet() { return ok }  // a turn that began while settling is waited out too
        }
    }

    /// The longest a scenario lets the *server* work on one turn before it gives up on it. A turn that starts a session's agent
    /// from cold (after a dashboard restart, or on a chat nobody has resumed for a while) first discovers tools and sets up the
    /// model, which takes well over a minute on a loaded CI runner; the app shows such a turn as running, and rightly so.
    nonisolated static let serverTurnBudget: TimeInterval = 300

    /// How long a turn may take to ask its question (an approval or a clarify card): the same cold start, then one tool call.
    nonisolated static let cardBudget: TimeInterval = 150

    /// `waitIdle` for a turn that may outlast `timeout` on the server. The app is stale only when it still shows a turn the
    /// server no longer runs, so when the chat is still busy after `timeout` this waits for the server's own turn to end and
    /// then gives the app `follow` seconds to show it. False: the app shows a turn after the server's is over (or the server
    /// never ended it within `serverTurnBudget`).
    func waitIdle(following chat: UXChat, _ timeout: TimeInterval = 90, follow: TimeInterval = 30) -> Bool {
        if waitIdle(timeout) { return true }
        waitServerIdle(chat, timeout: Self.serverTurnBudget)
        return waitIdle(follow)
    }

    // MARK: Opening

    /// Opens a fixture chat from the list (the row's identifier carries the stored id; the label the title).
    func open(_ chat: UXChat, file: StaticString = #filePath, line: UInt = #line) {
        var row = app.buttons["chat.row.\(chat.storedID)"]
        // Right after a launch the list is on screen with the row: nothing to pop (looking for it cost about 10 s on CI).
        if !(row.exists && row.isHittable) {
            popToRoot("chats.list")
            if !element("chats.list").exists { openTab("chats") }
        }
        if !row.appears(12) {
            row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS %@", chat.title)).firstMatch
        }
        if !row.exists {
            // The list has not heard of the chat yet: pull to refresh.
            scroll(up: false)
            _ = row.appears(10)
        }
        XCTAssertTrue(row.exists, "no list row for \(chat.title)", file: file, line: line)
        for attempt in 0..<3 {
            // The row is gone: the last tap did open the chat, whose page is only slow to show (a second tap would hit nothing).
            if attempt > 0, !row.exists { break }
            if !row.isHittable { _ = wait(4) { row.isHittable } }
            row.tap()
            if element("chat.transcript").appears(attempt == 0 ? 8 : 6) { break }
            note("the list row for \(chat.title) did not open on tap \(attempt + 1) (a swallowed tap)")
        }
        XCTAssertTrue(element("chat.transcript").appears(30), "the chat \(chat.title) did not open", file: file, line: line)
        pause(1.2)
    }

    func newChat() {
        startNewChat()
    }

    // MARK: Typing and sending

    /// Types into the composer without sending.
    func typeDraft(_ text: String) {
        type(text, into: composerField, "the composer")
    }

    func tapPrimary() {
        for id in ["composer.send", "composer.stop"] where app.buttons[id].exists {
            app.buttons[id].tap()
            return
        }
    }

    /// A quick burst of taps on one control (`count` taps within a fraction of a second: a hurried thumb).
    func burstTap(_ element: XCUIElement, _ count: Int) {
        guard element.appears(5) else { return XCTFail("burst target \(element) is missing") }
        element.tap(withNumberOfTaps: count, numberOfTouches: 1)
    }

    /// Types and sends, then waits until the turn is on its way (the Stop button shows) when it is expected to take a while.
    func sendAndWait(_ text: String, running: Bool = true) {
        send(text)
        if running { _ = waitRunning(15) }
    }

    /// Sends from the composer without the helper's pauses (one coordinate tap on the primary button).
    func tapSendNow() {
        let button = sendButton
        if button.appears(5) { button.tap() }
    }

    /// Queues the draft through Send's long-press menu ("Add to Queue"); false when the menu or its item is missing or disabled.
    @discardableResult
    func addToQueue() -> Bool {
        guard sendButton.appears(5) else { return false }
        sendButton.press(forDuration: 1.0)
        guard queueItem.appears(3), queueItem.isEnabled else {
            if queueItem.exists { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap() }
            return false
        }
        queueItem.tap()
        return true
    }

    /// The Send button once it has stopped moving. A fresh composer rides the keyboard up (the keyboard can rise a second or more
    /// after the text was typed), and a tap at the place the button had a moment ago lands on the keyboard instead.
    func settledSendButton(timeout: TimeInterval = 8) -> XCUIElement {
        var last = CGRect.zero
        var steady = 0
        let deadline = Date().addingTimeInterval(timeout)
        while steady < 3, Date() < deadline {
            let frame = sendButton.exists ? sendButton.frame : .zero
            steady = !frame.isEmpty && frame == last ? steady + 1 : 0
            last = frame
            pause(0.25)
        }
        return sendButton
    }

    // MARK: Gestures

    /// A back swipe from the left edge: slow drag to `fraction` of the width, hold, release (below half and no velocity the
    /// system cancels the pop; beyond it completes).
    func edgeSwipe(to fraction: CGFloat, hold: TimeInterval = 0.4) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: hold)
    }

    /// A back swipe let go long before half way, which leaves the chat on screen. `prepare` runs before each try (put the screen into
    /// the state to compare with, take the pictures). On a CI runner the synthesized drag sometimes completes the pop instead (8 of
    /// 11 runs of the mid-stream scenario, never on a Mac): the gesture was not the one asked for, so the chat is opened again and
    /// swiped again. Only when no try of `tries` stays is the scenario an ERROR.
    func cancelBackSwipe(in chat: UXChat, tries: Int = 4, prepare: () -> Void) {
        for attempt in 1...tries {
            prepare()
            edgeSwipe(to: 0.2, hold: 0.6)
            pause(1.5)
            if element("chat.transcript").exists { return }
            note("back swipe \(attempt) of \(tries) completed the pop instead of being cancelled")
            if attempt < tries { open(chat) }
        }
        XCTFail("no back swipe of \(tries) could be cancelled: each one completed the pop")
    }

    func goBack() {
        let back = app.buttons["BackButton"].firstMatch
        if back.exists { back.tap() } else { edgeSwipe(to: 0.8, hold: 0) }
        pause(0.8)
    }

    func goHome() {
        XCUIDevice.shared.press(.home)
        pause(1.5)
    }

    func foreground() {
        app.activate()
        pause(1.5)
    }

    // MARK: The header

    /// A picture of the navigation bar (nothing else): equal before and after something that must not touch it.
    func navBarPNG() -> Data {
        let bar = app.navigationBars.firstMatch
        return bar.exists ? bar.screenshot().pngRepresentation : Data()
    }

    /// The bar's picture once it is at rest, for a "before": the context gauge has its reading and two shots a second apart are
    /// the same. (A nightly run's "before" had the gauge's arc in another shade than every later picture.)
    func restingNavBarPNG(timeout: TimeInterval = 15) -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        let gauge = app.buttons["chat.context"]
        while Date() < deadline, !gauge.exists || (gauge.value as? String) == "No reading yet" { pause(0.5) }
        var last = navBarPNG()
        while Date() < deadline {
            pause(1)
            let next = navBarPNG()
            if next == last { return next }
            last = next
        }
        note("the navigation bar never came to rest within \(Int(timeout)) s")
        return last
    }

    /// How the bar changed: the number of differing pixels and their box (points), with both pictures and a red diff written
    /// next to the shots (`<name>-before.png`, `-after.png`, `-diff.png`); `nil` when they are identical.
    func barChange(from before: Data, to after: Data, name: String) -> String? {
        guard before != after else { return nil }
        func decode(_ data: Data) -> (CGImage, [UInt8])? {
            guard let image = UIImage(data: data)?.cgImage else { return nil }
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(
                    data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            return drawn ? (image, pixels) : nil
        }
        try? before.write(to: URL(fileURLWithPath: "\(dir)/\(name)-before.png"))
        try? after.write(to: URL(fileURLWithPath: "\(dir)/\(name)-after.png"))
        guard let (lhsImage, lhs) = decode(before), let (rhsImage, rhs) = decode(after) else { return "differs (could not decode)" }
        guard lhsImage.width == rhsImage.width, lhsImage.height == rhsImage.height else {
            return "sizes \(lhsImage.width)x\(lhsImage.height) and \(rhsImage.width)x\(rhsImage.height)"
        }
        let width = lhsImage.width
        var out = rhs
        var count = 0, minX = Int.max, maxX = 0, minY = Int.max, maxY = 0, step = 0
        for pixel in 0..<(lhs.count / 4) {
            let base = pixel * 4
            let delta = (0..<3).map { abs(Int(lhs[base + $0]) - Int(rhs[base + $0])) }.max() ?? 0
            if delta > 0 {
                count += 1
                step = max(step, delta)
                minX = min(minX, pixel % width); maxX = max(maxX, pixel % width)
                minY = min(minY, pixel / width); maxY = max(maxY, pixel / width)
                out[base] = 255; out[base + 1] = 0; out[base + 2] = 0; out[base + 3] = 255
            }
        }
        let scale = UITraitCollection.current.displayScale
        if let provider = CGDataProvider(data: Data(out) as CFData),
           let diff = CGImage(
               width: width, height: lhsImage.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
           ), let png = UIImage(cgImage: diff).pngData() {
            try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name)-diff.png"))
        }
        guard count > 0 else { return "the files differ but no pixel does (metadata)" }
        let summary = "\(count) pixels differ, x \(Int(Double(minX) / scale))…\(Int(Double(maxX) / scale)) pt, y \(Int(Double(minY) / scale))…\(Int(Double(maxY) / scale)) pt, largest channel step \(step)"
        // The system's glass is not redrawn the same each time: iOS 26.5 dithers the soft shadow under its capsules anew, and after a
        // cancelled swipe 27.2 keeps the capsules' shading of the swipe's last frame until something under the bar redraws (contour
        // lines over the capsules, one or two of 255 levels apart). Nobody can see that, wherever it is: noted, not a finding. A
        // title, button or fade that moved differs by a hundred levels and more.
        if step <= 3 {
            note("the bar's glass is shaded differently: \(summary)")
            return nil
        }
        return summary
    }

    // MARK: Text helpers

    /// Unique marker text for a message of this scenario run.
    func marker(_ word: String) -> String { "\(word)-\(runTag)" }

    /// The user bubbles' texts now on screen.
    var shownUserTexts: [String] { tree()?.userBubbles.map(\.text) ?? [] }

    /// The turn's end on the server (the second device waits for the gateway to report idle).
    func serverIdle(_ chat: UXChat, timeout: TimeInterval = 90) { waitServerIdle(chat, timeout: timeout) }
}

// MARK: Shared scenario shapes

extension UXCase {
    /// A fixture chat (one finished turn), the app launched signed in, the chat opened, the "before" picture taken.
    func startOnFixture(_ label: String, send: String? = "short hello", profile: String? = nil) -> UXChat {
        let chat = fixtureChat(label, send: send, profile: profile)
        startIfNeeded()
        open(chat)
        before()
        return chat
    }

    /// Settled: idle, the basic invariants, no duplicates, and the screen is what the server stored.
    func verifySettled(_ chat: UXChat, _ when: String, unique: [String] = [], allowQueue: Bool = false, timeout: TimeInterval = 90) {
        settle(chat, when, timeout: timeout)
        checkSettledScreen(chat, when, unique: unique, allowQueue: allowQueue)
    }

    /// Waits for the chat to come to rest; one that never does is a finding (and is stopped).
    func settle(_ chat: UXChat, _ when: String, timeout: TimeInterval = 90) {
        if !waitIdle(following: chat, timeout) {
            if stopButton.exists { stopButton.tap() }
            _ = waitIdle(30)
            finding("stale", "\(when): the chat still shows a running turn \(Int(timeout)) s after the scenario's last step and after the server's turn ended (or the turn outlived \(Int(timeout + Self.serverTurnBudget)) s there); the Stop button stayed")
        }
    }
}

extension UXCase {
    /// The "m:ss" of the header's "Working · m:ss" line (`chat.header.state`: its label carries the timer).
    func headerTimerSeconds() -> Int? {
        guard let tree = tree(), let state = tree.first("chat.header.state") else { return nil }
        guard let range = state.label.range(of: #"\d+:\d\d"#, options: .regularExpression) else { return nil }
        let parts = state.label[range].split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
    }
}
// swiftlint:enable line_length
