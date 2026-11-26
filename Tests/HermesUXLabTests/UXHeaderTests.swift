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

    func testHeaderBoxStableAcrossStates() throws {
        let chat = startOnFixture("header-states")
        let idle = titleFrame()
        shot("state-idle")
        checkLayout("idle header")
        if let label = tree()?.first("chat.header.state")?.label { finding("header", "an idle chat's header says '\(label)'") }
        // Working.
        sendAndWait(marker("hdr drip"))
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
        _ = app.buttons["approval.once"].firstMatch.waitForExistence(timeout: 40)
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
        pause(10)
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
            sendAndWait(marker("ht drip"))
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
