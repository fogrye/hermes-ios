import UIKit
import XCTest

/// An interactive back swipe that is let go before it completes leaves the chat on screen: the header (the title, the status
/// line under it, the fade where a long title is cut off, the buttons) must be exactly what it was before the swipe, and a
/// swipe that completes must leave the list's bar as it was before the chat opened.
///
/// Each method is one kind of header (a chat with a long and a short title, a Bot Chat, a group chat), in portrait and
/// landscape, with the keyboard down and up. The top of the window (the bar and a little more) is shot upright before the swipe
/// and after it settled, and the two are compared pixel by pixel; the shots are `swipemask-<tag>-<case>-<orientation>-…png`
/// in the audit's screens folder (`-win-` ones are the whole window). The swipe is a coordinate press at the left edge, a slow
/// drag to a fifth of the width, a hold and a release (progress under half and no velocity: the system cancels the pop).
@MainActor
final class BackSwipeAuditTests: AuditCase {
    private static let longChat = "very long chat title"
    private static let longBot = "averylongagenthandlethatsurelyoverflowsthebar"
    private static let roomName = "A deliberately long group chat name that overflows the bar"

    /// Every comparison is reported, not only the first one that fails (a finding in portrait must not hide landscape).
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
    }

    func testChatLongTitle() {
        run("chat-long", list: "chats.list", open: { self.openChat(Self.longChat) }, composer: "composer.text")
    }

    func testChatShortTitle() {
        run("chat-short", list: "chats.list", open: { self.openChat("Short title") }, composer: "composer.text")
    }

    func testBotChat() {
        run("bot", list: "bots.list", open: { self.openBotChat() }, composer: "composer.text")
    }

    func testGroupChat() {
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        ensureRoom()
        run("room", list: "bots.list", open: { self.openRoom() }, composer: "room.composer", launching: false)
    }

    /// The bar is its final self from the first frame of a chat that opens: the gauge's slot (the reading arrives a moment
    /// later) must not narrow the title after it was drawn. Each chat is opened cold (the first time after launch) and again
    /// from the cache, in portrait and in landscape; a screen recording (scripts/hdr-open.sh) is stepped frame by frame.
    /// The chats get a turn first, so the server has a live agent that reports its context window as soon as the chat attaches
    /// (an agent that is not built yet reports none, and the gauge's slot stays a clear ring).
    func testHeaderOpensWithItsFinalLayout() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list did not appear")
        pause(1.5)
        warmChats()
        for landscape in [false, true] {
            launch()
            openTab("chats")
            XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list did not appear")
            pause(1.5)
            rotate(landscape: landscape)
            for title in ["Short title", Self.longChat, "Short title", Self.longChat] {
                print("HDROPEN \(Self.tag) \(landscape ? "landscape" : "portrait") \(title) \(Date().timeIntervalSince1970)")
                openChat(title)
                settleHeader()
                pause(1.5)
                popToRoot("chats.list")
                pause(1.0)
            }
            rotate(landscape: false)
        }
    }

    /// A turn in each chat, so the server has a live agent for it (it reports its context window as soon as the chat attaches;
    /// an agent that is not built yet reports none and the gauge's slot stays a clear ring).
    private func warmChats() {
        for title in ["Short title", Self.longChat] {
            openChat(title)
            send("short hello")
            waitForReply()
            popToRoot("chats.list")
        }
    }

    /// Turning the phone with a chat open leaves the bar as it is in a chat opened in the new orientation: the title view
    /// follows the slot both ways (wider in landscape, narrower back in portrait).
    func testHeaderRotated() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list did not appear")
        pause(1.5)
        warmChats()
        for (name, keyword) in [("chat-long", Self.longChat), ("chat-short", "Short title")] {
            for startsLandscape in [false, true] {
                let from = startsLandscape ? "landscape" : "portrait"
                rotate(landscape: startsLandscape)
                popToRoot("chats.list")
                pause(1.0)
                openChat(keyword)
                settleHeader()
                rotate(landscape: !startsLandscape)
                pause(1.0)
                let region = barRegion(extra: 8)
                let turned = shot(region)
                save(turned, "\(name)-rotated-from-\(from)")
                popToRoot("chats.list")
                pause(1.0)
                openChat(keyword)
                settleHeader()
                let fresh = shot(region)
                save(fresh, "\(name)-fresh-after-\(from)")
                expectIdentical(turned, fresh, "\(name): the header turned from \(from) and one opened after turning", tag: "\(name)-rotated-\(from)")
            }
        }
        rotate(landscape: false)
    }

    /// The Bot Chat's header opens the agent's page on top of the chat: coming back to the chat (the Back button, a back swipe
    /// that completes, one that is cancelled first) shows the header as it was.
    func testBotChatAfterTheAgentPageWasOnIt() {
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        inBothOrientations {
            popToRoot("bots.list")
            openBotChat()
            pause(2.5)
            let region = barRegion(extra: 8)
            let before = shot(region)
            save(before, "bot-return-before")

            tap(element("chat.title"), "the Bot Chat header")
            XCTAssertTrue(element("agent.page").waitForExistence(timeout: 10), "the agent page did not open")
            pause(1.2)
            var back = app.buttons["BackButton"].firstMatch
            if !back.exists { back = app.navigationBars.buttons.element(boundBy: 0) }
            back.tap()
            pause(1.8)
            let afterButton = shot(region)
            save(afterButton, "bot-return-after-back-button")
            expectIdentical(before, afterButton, "the Bot Chat's header after Back from the agent page", tag: "bot-return-button")

            tap(element("chat.title"), "the Bot Chat header")
            XCTAssertTrue(element("agent.page").waitForExistence(timeout: 10), "the agent page did not open")
            pause(1.2)
            cancelledBackSwipe()
            pause(1.2)
            XCTAssertTrue(element("agent.page").exists, "the swipe popped the agent page instead of cancelling (harness)")
            completedBackSwipe()
            pause(1.8)
            XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 8), "the Bot Chat did not come back")
            let afterSwipe = shot(region)
            save(afterSwipe, "bot-return-after-swipe")
            expectIdentical(before, afterSwipe, "the Bot Chat's header after the agent page was swiped away", tag: "bot-return-swipe")
        }
    }

    /// Turning the phone after a cancelled swipe gives the bar what turning it gives a chat that was not swiped (the title view
    /// that was put back still follows its slot). One chat, opened once per start orientation: turned with no swipe, turned
    /// back, swiped and cancelled, turned again.
    func testChatLongTitleRotatedAfterACancelledSwipe() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list did not appear")
        pause(1.5)
        for startsLandscape in [false, true] {
            let from = startsLandscape ? "landscape" : "portrait"
            rotate(landscape: startsLandscape)
            popToRoot("chats.list")
            pause(1.0)
            openChat(Self.longChat)
            settleHeader()
            rotate(landscape: !startsLandscape)
            pause(1.0)
            let region = barRegion(extra: 8)
            let turned = shot(region)
            save(turned, "chat-long-turned-from-\(from)")
            rotate(landscape: startsLandscape)
            pause(1.0)
            cancelledBackSwipe()
            pause(1.2)
            XCTAssertTrue(element("composer.text").exists, "the swipe popped the chat instead of cancelling (harness)")
            rotate(landscape: !startsLandscape)
            pause(1.0)
            let swiped = shot(region)
            save(swiped, "chat-long-turned-after-cancel-from-\(from)")
            expectIdentical(turned, swiped, "the header turned after a cancelled swipe, from \(from)", tag: "chat-long-turned-\(from)")
        }
        rotate(landscape: false)
    }

    /// Waits for the context gauge (the last thing to join the bar) and a moment for the bar to settle around it.
    private func settleHeader() {
        _ = element("chat.context").waitForExistence(timeout: 10)
        pause(1.0)
    }

    // MARK: Flow

    private func run(
        _ name: String, list: String, open: () -> Void, composer: String, launching: Bool = true
    ) {
        if launching {
            launch()
            openTab(list == "bots.list" ? "bots" : "chats")
        }
        XCTAssertTrue(element(list).waitForExistence(timeout: 20), "the list \(list) did not appear")
        pause(1.5)
        inBothOrientations {
            var chatRegion: CGRect?
            for keyboard in [false, true] {
                let tag = "\(name)\(keyboard ? "-kb" : "")"
                popToRoot(list)
                pause(1.0)
                let listRegion = barRegion(extra: 0)
                let listBefore = shot(listRegion)
                save(listBefore, "\(tag)-list-before")

                open()
                if composer == "room.composer" { pause(2.5) } else { settleHeader() }
                if !keyboard { chatRegion = barRegion(extra: 8) }
                let region = chatRegion ?? barRegion(extra: 8)
                let quietBefore = shot(region)
                if keyboard { focus(composer) }
                let before = shot(region)
                save(before, "\(tag)-chat-before")
                save(windowShot(), "\(tag)-win-before")
                let tabBarBefore = tabBarState()
                log(tag, "before", tabBarBefore)

                cancelledBackSwipe()
                pause(1.2)
                XCTAssertTrue(element(composer).exists, "\(tag): the swipe popped the chat instead of cancelling (harness)")
                let after = shot(region)
                save(after, "\(tag)-chat-after-cancel")
                save(windowShot(), "\(tag)-win-after-cancel")
                let tabBarAfter = tabBarState()
                log(tag, "after-cancel", tabBarAfter)
                expectIdentical(before, after, "\(tag): the header after a cancelled back swipe", tag: tag)
                XCTAssertEqual(tabBarAfter, tabBarBefore, "\(tag): the tab bar changed with a cancelled back swipe")
                if keyboard {
                    // With the keyboard up the bar may have stepped aside (landscape): once the keyboard is gone it is back, and
                    // is what it was before the keyboard came.
                    dragKeyboardAway()
                    pause(1.2)
                    let quietAfter = shot(region)
                    save(quietAfter, "\(tag)-chat-after-cancel-keyboard-gone")
                    expectIdentical(quietBefore, quietAfter, "\(tag): the header once the keyboard is gone", tag: "\(tag)-quiet")
                }

                completedBackSwipe()
                XCTAssertTrue(element(list).waitForExistence(timeout: 10), "\(tag): the list did not come back")
                pause(1.8)
                XCTAssertTrue(tabBarState().contains("hittable"), "\(tag): the tab bar is missing after the completed back swipe")
                let listAfter = shot(listRegion)
                save(listAfter, "\(tag)-list-after-pop")
                save(windowShot(), "\(tag)-win-after-pop")
                expectIdentical(listBefore, listAfter, "\(tag): the list's bar after a completed back swipe", tag: "\(tag)-list")
                if !keyboard {
                    // The list under the bar after the chat was closed with the Back button instead: a swipe leaves what the
                    // button leaves (the search field shows or not, the scroll position is the same).
                    let tall = barRegion(extra: 140)
                    let afterSwipe = shot(tall)
                    save(afterSwipe, "\(tag)-list-tall-after-swipe")
                    open()
                    pause(2.0)
                    var back = app.buttons["BackButton"].firstMatch
                    if !back.exists { back = app.navigationBars.buttons.element(boundBy: 0) }
                    back.tap()
                    XCTAssertTrue(element(list).waitForExistence(timeout: 10), "\(tag): the list did not come back with Back")
                    pause(1.8)
                    let afterButton = shot(tall)
                    save(afterButton, "\(tag)-list-tall-after-button")
                    expectIdentical(afterSwipe, afterButton, "\(tag): the list after Back and after a swipe", tag: "\(tag)-list-tall")
                }
            }
        }
    }

    // MARK: Opening

    private func openBotChat() {
        popToRoot("bots.list")
        let row = element("bot.row.\(Self.longBot)")
        tap(row, "the long-named bot's row")
        XCTAssertTrue(element("chat.transcript").waitForExistence(timeout: 12), "the Bot Chat did not open")
    }

    private func openRoom() {
        popToRoot("bots.list")
        let row = app.elements(withIdentifierPrefix: "room.row.").firstMatch
        tap(row, "the room row")
        XCTAssertTrue(element("room.composer").waitForExistence(timeout: 12), "the room did not open")
    }

    private func ensureRoom() {
        if app.elements(withIdentifierPrefix: "room.row.").firstMatch.waitForExistence(timeout: 4) { return }
        tap(element("bots.new"), "the new button")
        tap(element("bots.new.room"), "the new group chat item", timeout: 5)
        XCTAssertTrue(element("newRoom.sheet").waitForExistence(timeout: 10), "the new group chat sheet did not open")
        type(Self.roomName, into: element("newRoom.name"), "the room name field")
        let key = app.keyboards.buttons.matching(NSPredicate(format: "label IN[c] {'return', 'done', 'go', 'next'}")).firstMatch
        if key.exists { key.tap() }
        pause(0.6)
        let members = app.elements(withIdentifierPrefix: "newRoom.bot.").allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(members.count, 2, "fewer than two agents to put in the room")
        for member in members.prefix(2) { member.tap() }
        pause(0.8)
        tap(element("newRoom.create"), "the Create button")
        XCTAssertTrue(element("room.composer").waitForExistence(timeout: 15), "the new room did not open")
        popToRoot("bots.list")
    }

    private func focus(_ composer: String) {
        let field = element(composer)
        XCTAssertTrue(field.waitForExistence(timeout: 10), "\(composer) is missing")
        for _ in 0..<5 {
            field.tap()
            if app.keyboards.firstMatch.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(app.keyboards.firstMatch.exists, "no keyboard")
        pause(1.0)
    }

    // MARK: Gestures

    /// Press at the left edge, drag a fifth of the width slowly, hold, lift: the system cancels the pop.
    private func cancelledBackSwipe() {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        let end = start.withOffset(CGVector(dx: window.frame.width * 0.2, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.6)
    }

    private func completedBackSwipe() {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        let end = start.withOffset(CGVector(dx: window.frame.width * 0.85, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
    }

    // MARK: Pixels

    /// The top of the window in points: the whole width, down to `extra` points under the navigation bar (or the first
    /// `extra + 56` points when the bar is not there: it steps aside while typing in landscape).
    private func barRegion(extra: CGFloat) -> CGRect {
        let window = app.windows.firstMatch.frame
        let bar = app.navigationBars.firstMatch
        let exists = bar.waitForExistence(timeout: 1)
        // From the top of the bar: the status bar above it has a clock that changes with the minute.
        let top = exists ? bar.frame.minY : 0
        let bottom = exists ? bar.frame.maxY : 56
        return CGRect(x: 0, y: top, width: window.width, height: min(bottom + extra, window.height) - top)
    }

    /// The whole screen, upright and with its orientation drawn in (the device's buffer is portrait: a phone turned left turns
    /// the picture a quarter turn, which the image may carry as its orientation or not).
    private func windowShot() -> UIImage {
        let raw = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = raw.scale
        let drawn = UIGraphicsImageRenderer(size: raw.size, format: format).image { _ in raw.draw(at: .zero) }
        guard isLandscape, drawn.size.height > drawn.size.width else { return drawn }
        let size = drawn.size
        return UIGraphicsImageRenderer(size: CGSize(width: size.height, height: size.width), format: format).image { context in
            context.cgContext.translateBy(x: 0, y: size.width)
            context.cgContext.rotate(by: -.pi / 2)
            drawn.draw(at: .zero)
        }
    }

    private func shot(_ region: CGRect) -> UIImage {
        let image = windowShot()
        let scale = image.scale
        let pixels = CGRect(x: region.minX * scale, y: region.minY * scale, width: region.width * scale, height: region.height * scale)
        guard let cropped = image.cgImage?.cropping(to: pixels) else { return image }
        return UIImage(cgImage: cropped, scale: scale, orientation: .up)
    }

    private func tabBarState() -> String {
        let bar = app.tabBars.firstMatch
        guard bar.exists else { return "absent" }
        return bar.isHittable ? "hittable" : "present, not hittable"
    }

    private func log(_ tag: String, _ when: String, _ tabBar: String) {
        let orientation = isLandscape ? "landscape" : "portrait"
        let title = element("chat.title")
        let titleFrame = title.exists ? "\(title.frame)" : "none"
        print("SWIPEMASK \(Self.tag) \(tag) \(orientation) \(when): title \(titleFrame), tab bar \(tabBar), keyboard \(app.keyboards.firstMatch.exists)")
    }

    private func save(_ image: UIImage, _ name: String) {
        let orientation = isLandscape ? "landscape" : "portrait"
        let path = "\(Self.screens)/swipemask-\(Self.tag)-\(name)-\(orientation).png"
        try? image.pngData()?.write(to: URL(fileURLWithPath: path))
    }

    /// Fails when anything in `after` differs from `before`; the differing pixels are written out as an image (red).
    private func expectIdentical(_ before: UIImage, _ after: UIImage, _ what: String, tag: String) {
        let result = Pixels.compare(before, after)
        let orientation = isLandscape ? "landscape" : "portrait"
        if result.differing != 0 {
            defect("\(what): \(result.differing) pixels differ (box \(result.box)); max channel step \(result.maxStep)")
            if let diff = result.diffImage { save(diff, "\(tag)-DIFF") }
        }
        XCTAssertEqual(result.differing, 0, "\(what) [\(orientation)]: \(result.differing) pixels differ, box \(result.box), step \(result.maxStep)")
    }
}

/// Pixel comparison of two screenshots (RGBA8, same size).
private enum Pixels {
    struct Result {
        var differing = 0
        var maxStep = 0
        var box = "-"
        var diffImage: UIImage?
    }

    static func rgba(_ image: UIImage) -> (bytes: [UInt8], width: Int, height: Int)? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? (bytes, width, height) : nil
    }

    static func compare(_ before: UIImage, _ after: UIImage) -> Result {
        guard let lhs = rgba(before), let rhs = rgba(after) else { return Result(differing: -1, box: "unreadable") }
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            return Result(differing: -1, box: "sizes \(lhs.width)x\(lhs.height) vs \(rhs.width)x\(rhs.height)")
        }
        var result = Result()
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        var diff = [UInt8](repeating: 0, count: lhs.bytes.count)
        for y in 0..<lhs.height {
            for x in 0..<lhs.width {
                let i = (y * lhs.width + x) * 4
                var step = 0
                for c in 0..<3 { step = max(step, abs(Int(lhs.bytes[i + c]) - Int(rhs.bytes[i + c]))) }
                // The image is dimmed where it agrees, red where it does not.
                let grey = UInt8(lhs.bytes[i] / 3)
                if step > 2 {
                    result.differing += 1
                    result.maxStep = max(result.maxStep, step)
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    diff[i] = 255; diff[i + 1] = 0; diff[i + 2] = 0
                } else {
                    diff[i] = grey; diff[i + 1] = grey; diff[i + 2] = grey
                }
                diff[i + 3] = 255
            }
        }
        if result.differing > 0 { result.box = "x \(minX)…\(maxX), y \(minY)…\(maxY) of \(lhs.width)x\(lhs.height)" }
        let provider = diff.withUnsafeBytes { CGDataProvider(data: Data($0) as CFData) }
        if let provider,
            let cgImage = CGImage(
                width: lhs.width, height: lhs.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: lhs.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            ) {
            result.diffImage = UIImage(cgImage: cgImage)
        }
        return result
    }
}
