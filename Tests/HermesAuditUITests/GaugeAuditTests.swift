import UIKit
import XCTest

/// The chat header's context gauge in every state a chat opens in: cold (the first open after launch), cached (the chat opened
/// again), after a turn, in a Bot Chat and in a new chat. Each step prints one `GAUGE` line (the gauge's presence, state and
/// frame) and shoots the top of the window, so a gauge that never shows a reading, is not tappable or moves can be told
/// from the log and the shots (`gauge-<tag>-<step>.png` in the audit's screens folder). The gauge is tapped where it is
/// enabled and the Context sheet must open.
@MainActor
final class GaugeAuditTests: AuditCase {
    private static let longChat = "Gauge a very long chat title"

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
    }

    /// What the gauge is right now, as one log line (and a shot of the bar).
    @discardableResult
    private func report(_ step: String, shoot: Bool = true) -> Bool {
        let gauge = element("chat.context")
        var line = "GAUGE \(Self.tag) \(step):"
        var tappable = false
        if gauge.exists {
            let frame = gauge.frame
            tappable = gauge.isEnabled && gauge.isHittable
            line += " exists enabled=\(gauge.isEnabled) hittable=\(gauge.isHittable) frame=\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
            line += " label='\(gauge.label)' value='\(gauge.value as? String ?? "")'"
        } else {
            line += " absent"
        }
        let title = element("chat.title")
        if title.exists { line += " title=\(Int(title.frame.minX)),\(Int(title.frame.width))" }
        print(line)
        if shoot {
            let window = app.windows.firstMatch
            let bar = XCUIScreen.main.screenshot().image
            let scale = bar.scale
            let rect = CGRect(x: 0, y: 0, width: bar.size.width * scale, height: min(window.frame.height, 150) * scale)
            if let cropped = bar.cgImage?.cropping(to: rect) {
                let data = UIImage(cgImage: cropped).pngData()
                try? data?.write(to: URL(fileURLWithPath: "\(Self.screens)/gauge-\(Self.tag)-\(step).png"))
            }
        }
        return tappable
    }

    /// Opens the Context sheet from the gauge (when it is tappable) and closes it again.
    private func openSheetFromGauge(_ step: String) {
        XCTAssertTrue(element("chat.context").exists, "\(step): the gauge is missing")
        guard element("chat.context").exists else { return }
        XCTAssertTrue(element("chat.context").isEnabled, "\(step): the gauge is disabled")
        element("chat.context").tap()
        let opened = element("context.sheet").waitForExistence(timeout: 6)
        XCTAssertTrue(opened, "\(step): tapping the gauge did not open the Context sheet")
        print("GAUGE \(Self.tag) \(step): tap opens the context sheet = \(opened)")
        if opened {
            pause(1.5)
            snap("gauge-\(step)-sheet")
            closeSheet()
        }
    }

    private func sample(_ step: String, over seconds: [TimeInterval]) {
        var last: TimeInterval = 0
        for second in seconds {
            pause(second - last)
            last = second
            report("\(step)-\(Int(second * 10))")
        }
    }

    /// Cold open, cached open, after a turn: the gauge's state, over the first seconds.
    func testGaugeStates() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list did not appear")
        pause(1.5)
        for (name, keyword) in [("short", "Gauge short"), ("long", Self.longChat)] {
            print("GAUGEOPEN \(Self.tag) \(name) cold \(Date().timeIntervalSince1970)")
            openChat(keyword)
            report("\(name)-cold-open")
            sample("\(name)-cold", over: [2, 6, 12])
            XCTAssertTrue(
                (element("chat.context").value as? String)?.contains("full") == true,
                "\(name): a cold chat shows no context reading after 12 s"
            )
            openSheetFromGauge("\(name)-cold")
            popToRoot("chats.list")
            pause(1)
        }
        for (name, keyword) in [("short", "Gauge short"), ("long", Self.longChat)] {
            print("GAUGEOPEN \(Self.tag) \(name) cached \(Date().timeIntervalSince1970)")
            openChat(keyword)
            report("\(name)-cached-open")
            sample("\(name)-cached", over: [2, 6])
            openSheetFromGauge("\(name)-cached")
            popToRoot("chats.list")
            pause(1)
        }
        openChat("Gauge short")
        send("short hello")
        waitForReply()
        report("short-after-turn")
        openSheetFromGauge("short-after-turn")
        popToRoot("chats.list")
        for (name, keyword) in [("short", "Gauge short"), ("long", Self.longChat)] {
            print("GAUGEOPEN \(Self.tag) \(name) after-turn \(Date().timeIntervalSince1970)")
            openChat(keyword)
            report("\(name)-after-turn-open")
            sample("\(name)-after-turn", over: [2, 6])
            popToRoot("chats.list")
        }
    }

    /// A cold chat's gauge is tapped the moment the chat is on screen, before the server has reported its window: the ring
    /// is a live button then too, and the sheet opens (it shows "No context data yet", or the reading once its own request
    /// answers). Run right after the stack was restarted, so the chat's agent is not built yet.
    func testGaugeTappedBeforeTheReading() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list did not appear")
        pause(1.5)
        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'chat.row.' AND label CONTAINS[c] 'Gauge short'")
        ).firstMatch
        scrollToTop(rowPrefix: "chat.row.")
        tap(row, "the 'Gauge short' row")
        XCTAssertTrue(element("chat.context").waitForExistence(timeout: 10), "the gauge is not in the bar of a chat that just opened")
        let first = report("empty-first-frame")
        print("GAUGE \(Self.tag) tapped-early: tappable=\(first) value='\(element("chat.context").value as? String ?? "")'")
        XCTAssertTrue(first, "the gauge is not tappable before its reading")
        element("chat.context").tap()
        XCTAssertTrue(element("context.sheet").waitForExistence(timeout: 6), "tapping the early gauge did not open the Context sheet")
        snap("gauge-tapped-early-sheet", settle: 0.2)
        pause(2.5)
        snap("gauge-tapped-early-sheet-later", settle: 0.2)
        closeSheet()
        sample("after-early-tap", over: [2, 5])
    }

    /// A new chat has no session until its first message; a Bot Chat is a chat of its own kind.
    func testGaugeNewAndBotChat() {
        launch()
        openTab("chats")
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 20), "the chat list did not appear")
        pause(1.5)
        startNewChat()
        report("new-empty")
        send("short hello")
        waitForReply()
        sample("new-after-turn", over: [1, 4])
        openSheetFromGauge("new-after-turn")
        popToRoot("chats.list")
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
        tap(element("bot.row.scout"), "the scout bot's row")
        pause(1.0)
        _ = element("composer.text").waitForExistence(timeout: 10)
        report("bot-open-empty")
        send("short hello")
        waitForReply()
        sample("bot-after-turn", over: [1, 4])
        openSheetFromGauge("bot-after-turn")
        // The Bot Chat now has a session: reopened, the gauge is there from the first frame.
        popToRoot("bots.list")
        tap(element("bot.row.scout"), "the scout bot's row")
        _ = element("composer.text").waitForExistence(timeout: 10)
        report("bot-reopened")
        sample("bot-reopened", over: [2, 6])
        XCTAssertTrue(
            (element("chat.context").value as? String)?.contains("full") == true, "bot: a reopened Bot Chat shows no reading after 6 s"
        )
        openSheetFromGauge("bot-reopened")
    }
}
