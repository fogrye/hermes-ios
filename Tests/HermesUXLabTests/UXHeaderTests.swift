// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// The chat header (avatar, title, one state line): its box must be the same in every state, and a hard title (very long,
/// emoji, right to left, a single character) must fit between the back button and the buttons on the right.
@MainActor
final class UXHeaderTests: UXCase {
    private func titleFrame() -> CGRect? { tree()?.first("chat.title")?.frame }

    private func expectSame(_ reference: CGRect?, _ now: CGRect?, _ state: String) {
        guard let reference, let now else { return finding("header", "no title frame in state \(state)") }
        // The avatar-and-title row moves up by half the state line's height when the line arrives (by design, inside a box that
        // keeps its size); the horizontal position and the width never change.
        if abs(reference.minX - now.minX) > 1.5 || abs(reference.minY - now.minY) > 10 || abs(reference.width - now.width) > 1.5 || abs(reference.height - now.height) > 1.5 {
            finding("header", "the title view is \(fmt(now)) in state \(state) but was \(fmt(reference)) when idle (it must not move or resize with the state)")
        }
    }

    /// The header's state line when it names the connection ("Connecting…", "Offline", "Sign-in required"), lower-cased; `nil`
    /// once the socket is back.
    private func connectionLine() -> String? {
        guard let label = tree()?.first("chat.header.state")?.label.lowercased() else { return nil }
        return ["connecting", "offline", "sign-in required"].contains { label.contains($0) } ? label : nil
    }

    /// The most a reconnect takes once the server is back: the gateway waits 1, 2, 4, 8, 16 and then 30 s between attempts (plus up
    /// to a second of jitter; `GatewayClient.Timing.maxBackoff`), so a dashboard that becomes ready just after an attempt failed
    /// is found by the next one, up to 31 s later, and the attempt itself (ticket, socket, `gateway.ready`, the chat's re-attach)
    /// is several times slower on a loaded runner. A fixed pause shorter than that judges the app before it was told to look.
    private static let reconnectBudget: TimeInterval = 75

    func testHeaderBoxStableAcrossStates() throws {
        let chat = startOnFixture("header-states")
        let idle = titleFrame()
        shot("state-idle")
        checkLayout("idle header")
        if let label = tree()?.first("chat.header.state")?.label { finding("header", "an idle chat's header says '\(label)'") }
        // Working.
        sendAndWait(marker("hdr endless"))
        pause(2)
        shot("state-working")
        expectSame(idle, titleFrame(), "working")
        checkLayout("working header")
        if tree()?.first("chat.header.state")?.label.contains("Working") != true { finding("header", "no 'Working' line while a turn runs: \(tree()?.first("chat.header.state")?.label ?? "none")") }
        stopButton.tap()
        _ = waitIdle(30)
        expectSame(idle, titleFrame(), "idle after stop")
        // Waiting for the user.
        send(marker("approve please"))
        _ = app.buttons["approval.once"].firstMatch.waitForExistence(timeout: Self.cardBudget)
        pause(1)
        shot("state-waiting")
        expectSame(idle, titleFrame(), "waiting for you")
        if tree()?.first("chat.header.state")?.label.contains("Waiting") != true { finding("header", "no 'Waiting for you' line while an approval waits: \(tree()?.first("chat.header.state")?.label ?? "none")") }
        app.buttons["approval.once"].firstMatch.tap()
        _ = waitIdle(60)
        shot("state-approval-answered")
        expectSame(idle, titleFrame(), "idle after the approval")
        // Offline.
        UXHost.stack("dash-stop")
        pause(8)
        shot("state-offline")
        expectSame(idle, titleFrame(), "offline")
        note("header offline: \(tree()?.first("chat.header.state")?.label ?? "none")")
        checkLayout("offline header")
        UXHost.stack("dash-start")
        let dashboardBack = Date()
        let reconnected = wait(Self.reconnectBudget) { self.connectionLine() == nil }
        note("the header left its connection state \(Int(Date().timeIntervalSince(dashboardBack))) s after the dashboard was ready again")
        if !reconnected {
            finding("stale", "header states, end: the header still says '\(connectionLine() ?? "?")' \(Int(Self.reconnectBudget)) s after the dashboard was back (the gateway retries at least every 31 s)")
        }
        pause(2)
        expectSame(idle, titleFrame(), "reconnected")
        checkIdle("header states, end")
        _ = chat
    }

    func testHardTitles() throws {
        let titles = [
            "A very long title that goes on and on and on past any sensible width of a navigation bar \(runTag)",
            "🎉🥳 Emoji title 👨‍👩‍👧‍👦 \(runTag)",
            "عنوان طويل جدا باللغة العربية لاختبار الاتجاه \(runTag)",
            "X",
            "Unbroken" + String(repeating: "W", count: 60) + runTag,
        ]
        let chats = titles.map { fixtureChat("hard", send: "short hello", title: $0) }
        start()
        for (index, chat) in chats.enumerated() {
            open(chat)
            shot("title-\(index)")
            checkLayout("title \(index) idle")
            let idle = titleFrame()
            sendAndWait(marker("ht endless"))
            pause(2)
            checkLayout("title \(index) working")
            expectSame(idle, titleFrame(), "title \(index) working")
            rotate(landscape: true)
            checkLayout("title \(index) landscape")
            shot("title-\(index)-landscape")
            rotate(landscape: false)
            stopButton.tap()
            _ = waitIdle(30)
            goBack()
            XCTAssertTrue(element("chats.list").waitForExistence(timeout: 10))
        }
    }
}
// swiftlint:enable line_length
