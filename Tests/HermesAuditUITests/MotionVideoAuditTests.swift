import XCTest

/// Slow, hands-off passes for screen recording (`xcrun simctl io <udid> recordVideo`): each pass writes wall-clock marks
/// to `marks-<tag>.txt` so frames can be cut around a transition. The assertions are the layout facts the frames show.
final class MotionVideoAuditTests: AuditCase {
    private func mark(_ name: String, _ extra: String = "") {
        let line = String(format: "%.3f %@ %@ %@\n", Date().timeIntervalSince1970, isLandscape ? "landscape" : "portrait", name, extra)
        let url = URL(fileURLWithPath: "\(Self.screens)/marks-\(Self.tag).txt")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func tailFrame() -> CGRect? {
        let blocks = app.descendants(matching: .any).matching(identifier: "chat.message.assistant").allElementsBoundByIndex
        return blocks.last.flatMap { try? $0.snapshot().frame }
    }

    /// The Chats title collapse, hands-off: small drags up (the big title fades out as the small one fades in and slides up),
    /// a pause, then the same back down. Marks cut the video; `waiting` is the first scroll.
    func testChatsTitleCollapse() throws {
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the chat list did not appear")
        for landscape in [false, true] {
            rotate(landscape: landscape)
            pause(2)
            let list = element("chats.list")
            func drag(_ dy: CGFloat) {
                let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy > 0 ? 0.35 : 0.75))
                let end = top.withOffset(CGVector(dx: 0, dy: -dy))
                top.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 1)
            }
            mark("collapse-start")
            drag(100)
            mark("collapsed")
            pause(1.5)
            drag(-100)
            mark("collapse-end")
            pause(1)
        }
        rotate(landscape: false)
    }

    /// Streams a reply with no input from the test; the video holds the last streaming frames and the first finished ones.
    func testCursorVideo() throws {
        launch()
        for landscape in [false, true] {
            rotate(landscape: landscape)
            startNewChat()
            send("slow long answer please")
            dragKeyboardAway()
            XCTAssertTrue(element("chat.message.assistant").waitForExistence(timeout: 30))
            pause(3)
            jumpToEnd()
            mark("stream-start")
            var count = 0
            let deadline = Date().addingTimeInterval(240)
            while !(element("chat.turn.copy").exists && element("chat.turn.copy").isHittable), Date() < deadline {
                if element("chat.scrollToBottom").exists, element("chat.scrollToBottom").isHittable { element("chat.scrollToBottom").tap() }
                count += 1
            }
            mark("finished", "samples=\(count)")
            pause(0.3)
            mark("after", "tail-after=\(tailFrame().map { "\($0)" } ?? "nil") actions=\((try? element("chat.turn.actions").snapshot().frame).map { "\($0)" } ?? "nil")")
            pause(2)
        }
        rotate(landscape: false)
    }

    /// A reply that ends in a code block, then one that ends in a table: streams slowly, stills while it runs and after.
    func testCursorEnds() throws {
        launch()
        for (keyword, name) in [("endfence", "fence"), ("endtable", "table")] {
            startNewChat()
            send("slow \(keyword) please")
            dragKeyboardAway()
            XCTAssertTrue(element("chat.message.assistant").waitForExistence(timeout: 30))
            mark("\(name)-start")
            for index in 0..<4 {
                pause(1.5)
                snap("cursorend-\(name)-\(index)", settle: 0)
            }
            let deadline = Date().addingTimeInterval(120)
            while !(element("chat.turn.copy").exists && element("chat.turn.copy").isHittable), Date() < deadline { pause(0.5) }
            mark("\(name)-finished")
            pause(1)
            snap("cursorend-\(name)-done", settle: 0)
        }
    }

    // MARK: Approval card fold

    /// The card's "More options" row: expands (the extra answers appear above the row, the card grows, the followed end stays
    /// in view), then collapses. Meant for a recording with slow animations: marks cut the video, the pauses are long enough
    /// for a 10x slowed spring. `scrolledUp` leaves the reader mid-history first (the card then opens in place).
    private func approvalFold(scrolledUp: Bool) throws {
        launch()
        for landscape in [false, true] {
            rotate(landscape: landscape)
            startNewChat()
            if scrolledUp {
                send("long answer please")
                waitForReply(timeout: 90)
            }
            send("approve please")
            XCTAssertTrue(element("chat.approval").waitForExistence(timeout: 60), "the approval card did not appear")
            dragKeyboardAway()
            let tag = scrolledUp ? "mid" : "end"
            let more = app.buttons["approval.more"]
            if scrolledUp { jumpToEnd() }
            XCTAssertTrue(more.waitForExistence(timeout: 10), "More options is missing")
            if scrolledUp {
                // A little up from the end (more on its side, where the viewport is short): the card stays on screen, the
                // reader is no longer following the end.
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: isLandscape ? 0.53 : 0.48))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            pause(1.0)
            snap("approval-\(tag)-collapsed")
            let collapsed = more.frame
            XCTAssertGreaterThan(more.frame.minY, app.buttons["approval.once"].frame.maxY, "the expander is under the answers")
            mark("approval-\(tag)-expand")
            more.tap()
            pause(0.3)
            snap("approval-\(tag)-expanding", settle: 0)
            pause(5)
            mark("approval-\(tag)-expanded")
            snap("approval-\(tag)-expanded", settle: 0)
            XCTAssertTrue(app.buttons["approval.session"].exists && app.buttons["approval.always"].exists, "the extra answers are missing")
            XCTAssertLessThan(app.buttons["approval.always"].frame.maxY, more.frame.minY + 1, "the extra answers are above the row")
            if !scrolledUp {
                XCTAssertTrue(more.isHittable, "the expanded card's last row is under the composer")
                XCTAssertTrue(app.buttons["approval.always"].isHittable, "an extra answer is under the composer")
            }
            XCTAssertEqual(more.label, "Fewer options")
            XCTAssertGreaterThan(more.frame.minY, collapsed.minY - 1, "the row moved up on expanding")
            // Opened in place a few points above the end, the card's last row can be under the composer: scroll to it.
            if scrolledUp {
                jumpToEnd()
                for _ in 0..<3 where !more.isHittable {
                    scroll(up: true, fast: false)
                    jumpToEnd()
                }
                XCTAssertTrue(more.isHittable, "the card's last row cannot be reached")
            }
            mark("approval-\(tag)-collapse")
            more.tap()
            pause(0.3)
            snap("approval-\(tag)-collapsing", settle: 0)
            pause(5)
            mark("approval-\(tag)-collapsed-again")
            snap("approval-\(tag)-collapsed-again", settle: 0)
            XCTAssertFalse(app.buttons["approval.session"].exists, "the extra answers stayed")
            tapIfPresent(app.buttons["approval.deny"], timeout: 5)
            waitForReply(timeout: 90)
        }
        rotate(landscape: false)
    }

    func testApprovalFoldAtTheEnd() throws { try approvalFold(scrolledUp: false) }

    func testApprovalFoldMidHistory() throws { try approvalFold(scrolledUp: true) }

    /// The connection card's "Details" row on a phone on its side.
    func testConnectionDetailsFold() throws {
        launch()
        rotate(landscape: true)
        startNewChat()
        send("mcpenable please")
        XCTAssertTrue(element("chat.connection").waitForExistence(timeout: 60), "the connection card did not appear")
        dragKeyboardAway()
        let details = app.buttons["connection.details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5), "Details is missing")
        pause(1.0)
        snap("connection-collapsed")
        mark("connection-expand")
        details.tap()
        pause(0.3)
        snap("connection-expanding", settle: 0)
        pause(5)
        mark("connection-expanded")
        snap("connection-expanded", settle: 0)
        XCTAssertEqual(details.label, "Hide details")
        details.tap()
        pause(5)
        snap("connection-collapsed-again", settle: 0)
        XCTAssertEqual(details.label, "Details")
        rotate(landscape: false)
    }

    /// The header while a turn runs: the timer counts and nothing moves between two shots a few seconds apart.
    func testWorkingHeader() throws {
        launch()
        expect("workhdr-a", "workhdr-b")
        inBothOrientations {
            startNewChat()
            send("slow long please")
            dragKeyboardAway()
            XCTAssertTrue(element("chat.message.assistant").waitForExistence(timeout: 30))
            snap("workhdr-a", settle: 0)
            pause(4)
            snap("workhdr-b", settle: 0)
        }
    }

    /// Search open, type, close; no screenshots in between so the frames are not disturbed.
    func testSearchVideo() throws {
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30))
        pause(2)
        for landscape in [false, true] {
            rotate(landscape: landscape)
            pause(1)
            let magnifier = app.buttons["chats.search"]
            XCTAssertTrue(magnifier.waitForExistence(timeout: 5), "the magnifier is missing")
            mark("open")
            magnifier.tap()
            pause(2)
            mark("type")
            app.textFields["Search sessions"].typeText("aud")
            pause(2)
            mark("close")
            app.buttons["chats.searchClose"].tap()
            pause(2)
            mark("closed")
        }
        rotate(landscape: false)
    }

    /// Fresh launch (signed in, caches warm) in the phone's current orientation.
    func testColdLaunchVideo() throws {
        launch()
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30))
        pause(3)
        for landscape in [false, true] {
            app.terminate()
            rotate(landscape: landscape)
            pause(1)
            mark("launch")
            app = XCUIApplication()
            app.launchEnvironment["HERMES_UITEST_SERVER"] = Self.server
            app.launch()
            _ = element("chats.list").waitForExistence(timeout: 40)
            mark("loaded")
            pause(2)
            snap("coldlaunch-final")
        }
        rotate(landscape: false)
    }

    // MARK: Live Activity (Dynamic Island compact and expanded, Lock Screen)

    private func allowLiveActivities() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN {'Allow', 'Always Allow'}")).firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    private func islandShots(_ name: String) {
        allowLiveActivities()
        pause(2)
        snap("la-\(name)-compact")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(forDuration: 1.5)
        pause(1.2)
        snap("la-\(name)-expanded")
        XCUIDevice.shared.press(.home)
        pause(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        pause(3)
        allowLiveActivities()
        pause(2)
        snap("la-\(name)-lock")
    }

    func testLiveActivityApproval() throws {
        launch()
        startNewChat()
        send("approve docker please")
        XCTAssertTrue(element("chat.approval").waitForExistence(timeout: 60), "the approval card did not appear")
        XCUIDevice.shared.press(.home)
        pause(4)
        islandShots("approval")
    }

    /// Safari in front, the phone turned to landscape: the compact pill, then it is pressed on the element springboard
    /// reports for it (the Home Screen stays portrait, so the activity sits in a thin pill at the left edge).
    private func landscapeIslandShots(_ name: String) {
        XCUIDevice.shared.press(.home)
        pause(3)
        allowLiveActivities()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.launch()
        pause(2)
        rotate(landscape: true)
        snap("la-landscape-\(name)-compact")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        try? springboard.debugDescription.write(toFile: "\(Self.screens)/la-landscape-springboard-hierarchy.txt", atomically: true, encoding: .utf8)
        let isActivity = NSPredicate(format: "identifier CONTAINS 'jindo-container'")
        let activity = springboard.descendants(matching: .any).matching(isActivity).firstMatch
        guard activity.waitForExistence(timeout: 5) else {
            defect("no Live Activity element in the springboard hierarchy in landscape")
            rotate(landscape: false)
            return
        }
        try? "frame \(activity.frame)\n".write(toFile: "\(Self.screens)/la-landscape-\(name)-frame.txt", atomically: true, encoding: .utf8)
        activity.press(forDuration: 1.0)
        pause(1.2)
        snap("la-landscape-\(name)-expanded")
        rotate(landscape: false)
    }

    func testLiveActivityLandscape() throws {
        launch()
        startNewChat()
        send("slow long answer please")
        landscapeIslandShots("working")
    }

    func testLiveActivityLandscapeApproval() throws {
        launch()
        startNewChat()
        send("approve docker please")
        XCTAssertTrue(element("chat.approval").waitForExistence(timeout: 60), "the approval card did not appear")
        landscapeIslandShots("approval")
    }

    func testLiveActivityWorking() throws {
        launch()
        startNewChat()
        send("slow long answer please")
        XCUIDevice.shared.press(.home)
        pause(4)
        islandShots("working")
    }
}
