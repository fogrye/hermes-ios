// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Server faults injected through the host bridge: the dashboard or the whole server restarting mid-turn, the network gone,
/// an expired session, a provider that stalls, fails or drops the stream.
@MainActor
final class UXServerTests: UXCase {
    func testDashboardRestartMidTurn() throws {
        let chat = startOnFixture("dash-restart")
        sendAndWait(marker("dsr drip"))
        pause(3)
        UXHost.stack("dash-restart")
        pause(4)
        shot("after-restart")
        checkChatScreen("after the dashboard restarted mid-turn")
        note("header while the dashboard was restarting: \(tree()?.first("chat.title")?.label ?? "none")")
        verifySettled(chat, "dashboard restarted mid-turn", timeout: 120)
    }

    func testServerKillMidTurn() throws {
        let chat = startOnFixture("server-kill")
        sendAndWait(marker("srv drip"))
        pause(3)
        UXHost.stack("server-restart")  // the dashboard and the gateway that runs the turn both go
        pause(5)
        shot("after-server-restart")
        checkChatScreen("after the whole server restarted mid-turn")
        // The turn died with the gateway: the app must not stay on "working" for ever.
        if !wait(60, { !self.stopButton.exists }) {
            finding("stale", "after a server restart the chat still shows the turn as running 60 s later (Stop and the working header stay)")
            stopButton.tap()
        }
        pause(2)
        checkIdle("server restarted mid-turn")
        checkChatScreen("server restarted mid-turn settled")
        // The chat is usable again.
        send(marker("after restart short"))
        _ = waitIdle(60)
        checkIdle("a send after the server restart")
        checkMatchesServer(chat, "after the server restart")
    }

    func testOfflineSendThenReconnect() throws {
        let chat = startOnFixture("offline-send")
        UXHost.stack("dash-stop")
        pause(3)
        let text = marker("offline short")
        typeDraft(text)
        tapSendNow()
        pause(3)
        shot("offline-sent")
        checkChatScreen("a message sent offline")
        checkResponsive("sent offline")
        note("retry offered offline: \(tree()?.exists("chat.retry") ?? false)")
        UXHost.stack("dash-start")
        // The app reconnects by itself; a failed row offers Retry.
        pause(8)
        if let retry = tree(), retry.exists("chat.retry") { app.buttons["chat.retry"].firstMatch.tap() }
        _ = waitIdle(60)
        shot("after-reconnect")
        checkIdle("offline send, reconnected")
        checkNoDuplicates("offline send, reconnected", unique: [text])
        let stored = serverHistory(chat).filter { $0.role == "user" && $0.text.contains(text) }.count
        let shown = shownUserTexts.filter { $0.contains(text) }.count
        note("stored \(stored), shown \(shown)")
        if stored > 1 || shown > 1 { finding("duplicate", "the message sent offline is stored \(stored) times and shown \(shown) times after reconnecting") }
        if stored == 0 && shown > 0 { finding("data-loss", "the message sent offline is shown as sent but never reached the server (\(tree()?.exists("chat.retry") == true ? "retry still offered" : "no retry offered"))") }
        checkMatchesServer(chat, "offline send, reconnected")
    }

    func testOfflineColdLaunchAndSend() throws {
        let chat = fixtureChat("offline-cold", send: "short hello")
        start()
        open(chat)
        pause(4)  // the transcript reaches the disk
        goBack()
        app.terminate()
        UXHost.stack("dash-stop")
        pause(1)
        start(reset: false)
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the cached list did not show offline")
        pause(2)
        shot("offline-list")
        checkAlive("cold launch offline")
        open(chat)
        shot("offline-chat")
        checkChatScreen("a cached chat offline")
        typeDraft(marker("offline2 short"))
        tapSendNow()
        pause(3)
        checkChatScreen("sent offline from a cold launch")
        UXHost.stack("dash-start")
        pause(10)
        if tree()?.exists("chat.retry") == true { app.buttons["chat.retry"].firstMatch.tap() }
        verifySettled(chat, "offline cold launch, reconnected", timeout: 60)
    }

    func testAuthExpiryMidSession() throws {
        let chat = startOnFixture("auth-expiry")
        UXHost.stack("rotate-secret")  // every token the app holds is now invalid
        pause(3)
        typeDraft(marker("expired short"))
        tapSendNow()
        pause(5)
        shot("after-expiry-send")
        checkAlive("send with an expired session")
        checkResponsive("send with an expired session")
        // Expected: the app notices (Login with a notice, or a sign-in prompt) and does not spin or lose the user's text silently.
        let login = app.textFields["login.url"].waitForExistence(timeout: 40) || app.buttons["login.signIn"].exists || tree()?.exists(prefix: "login.") == true
        shot("auth-expired-state")
        note("login shown after the session expired: \(login)")
        if !login {
            let tree = tree()
            if tree?.exists("chat.loading") == true { finding("stale", "the app spins on 'loading' with an expired session") }
            finding("auth", "40 s after the session was revoked the app is not at the login screen and shows no sign-in prompt (state: \(tree?.first("chat.title")?.label ?? "no chat title"))")
        }
        _ = chat
    }

    func testStalledProvider() throws {
        let chat = startOnFixture("stalled-provider")
        sendAndWait(marker("stalltest stall"))
        pause(4)
        func timer() -> Int? { headerTimerSeconds() }
        let first = timer()
        pause(6)
        let second = timer()
        if let first, let second, second <= first { finding("timer", "the header timer did not advance during a stalled turn (\(first) s, then \(second) s)") }
        if first == nil { finding("header", "no timer in the header while the provider stalls") }
        shot("stalled")
        checkChatScreen("provider stalled 10 s")
        stopButton.tap()
        verifySettled(chat, "stalled turn stopped", timeout: 30)
    }

    func testProviderError() throws {
        let chat = startOnFixture("provider-error")
        sendAndWait(marker("boom"), running: false)
        XCTAssertTrue(wait(40) { self.tree()?.exists("chat.notice.error") == true || self.tree()?.exists("chat.error.retry") == true }, "no error card after a provider error")
        shot("error-card")
        checkChatScreen("provider error")
        let retry = app.buttons["chat.error.retry"].firstMatch
        if retry.exists {
            retry.tap()
            pause(4)
            let errors = tree()?.all("chat.notice.error").count ?? 0
            if errors > 1 { finding("duplicate", "\(errors) error cards after Retry of a failing turn") }
        }
        verifySettled(chat, "provider error", timeout: 40)
    }

    func testProviderDropsTheStream() throws {
        let chat = startOnFixture("provider-drop")
        sendAndWait(marker("dropped midreset"), running: false)
        if !wait(90, { !self.stopButton.exists }) {
            finding("stale", "the turn is still 'running' 90 s after the provider dropped the stream")
            stopButton.tap()
        }
        pause(2)
        shot("after-drop")
        checkChatScreen("provider dropped the stream")
        checkIdle("provider dropped the stream")
        checkMatchesServer(chat, "provider dropped the stream")
    }

    func testProviderDownMidTurn() throws {
        let chat = startOnFixture("provider-down")
        sendAndWait(marker("pdown drip"))
        pause(3)
        UXHost.stack("mock-stop")
        if !wait(90, { !self.stopButton.exists }) {
            finding("stale", "the provider went away mid-turn and the turn is still 'running' 90 s later")
            stopButton.tap()
        }
        pause(2)
        shot("provider-gone")
        checkChatScreen("provider went away mid-turn")
        UXHost.stack("mock-start")
        pause(2)
        send(marker("recovered short"))
        _ = waitIdle(60)
        checkIdle("a send once the provider is back")
        checkMatchesServer(chat, "provider back")
    }

    func testRaggedStream() throws {
        let chat = startOnFixture("ragged-stream")
        sendAndWait(marker("ragged long"))
        for sample in 0..<6 {
            pause(5)
            checkChatScreen("ragged stream sample \(sample)")
        }
        stopButton.tap()
        verifySettled(chat, "ragged stream stopped", timeout: 40)
    }
}
// swiftlint:enable line_length
