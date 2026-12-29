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
        // The restart kills the turn; the server then writes a crash-recovery note and runs the turn again from a cold agent
        // (over a minute on a loaded runner: the CI run showed "Thinking 1m 21s" after the app had looked idle in the gap). The
        // phone is stale only if it still shows a turn once that one has a stored reply.
        if !waitServerReply(chat) { note("the server stored no reply within \(Int(Self.serverTurnBudget)) s of the restart") }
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
        // The turn died with the gateway: the app must not stay on "working" for ever. It learns that by reconnecting (once the
        // server answers again the socket's next attempt is at most 11 s away) and re-attaching (the resume and the history reads
        // against a dashboard that has just started: seconds each on a loaded runner), so the wait does not crowd the app with
        // accessibility snapshots while that is under way.
        if !waitPaced(60, { !self.stopButton.exists }) {
            finding("stale", "after a server restart the chat still shows the turn as running 60 s later (Stop and the working header stay)")
            stopButton.tap()
        }
        pause(2)
        checkIdle("server restarted mid-turn")
        checkChatScreen("server restarted mid-turn settled")
        // The chat is usable again. The first turn after a restart starts the session's agent from cold, which outlasts a minute
        // on a loaded runner (the CI recordings: 65 s of "Thinking" before the first word of a one-line answer): the chat may only
        // be called stale once the server's own turn is over.
        send(marker("after restart short"))
        _ = waitIdle(following: chat, 60)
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
        // The first turn after a restart starts the session's agent from cold, which outlasts a minute on a loaded runner: the
        // chat may only be called stale once the server's own turn is over.
        _ = waitIdle(following: chat, 60)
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
        typeDraft(marker("expired short"))  // half-typed when the session dies
        UXHost.stack("rotate-secret")  // the dashboard restarts and no longer accepts the phone's token: an expired session
        let revoked = Date()  // the dashboard answers again (`stack` returns when it is ready): the app's part starts here
        shot("after-rotate")
        // The socket dropped with the dashboard, its reconnect and every REST call now answer 401/403: the app has to notice by
        // itself (nobody taps anything) and say why the user is looking at a sign-in screen. Its part of the wait is the sleep before
        // the socket's next attempt (at most `GatewayClient.Timing.maxBackoff`, 10 s, plus 1 s of jitter: the app slept through the
        // restart, which took 4 s on a dev Mac and 23 to 85 s on CI) and then the refused upgrade, `/api/auth/me` answering 401 and the Login screen
        // (under a second on a dev Mac). The clock starts when the dashboard is back, so a slow restart is not charged to the app,
        // and the limit leaves room for a loaded runner. The screen is asked once every 1.5 s, in one snapshot: a poll back to back
        // crowds the app's main thread out on that runner.
        let limit = 30
        let giveUp = 60
        let login = waitPaced(TimeInterval(giveUp)) { self.tree()?.exists("login.url") == true }
        let seconds = Int(Date().timeIntervalSince(revoked))
        shot("auth-expired-state")
        note("login shown \(seconds) s after the session was revoked: \(login)")
        checkAlive("session revoked mid-chat")
        if !login {
            let tree = tree()
            if tree?.exists("chat.loading") == true { finding("stale", "the app spins on 'loading' with an expired session") }
            finding("auth", "\(giveUp) s after the session was revoked the app is not at the login screen and shows no sign-in prompt (state: \(tree?.first("chat.title")?.label ?? "no chat title"))")
        } else {
            if seconds > limit { finding("auth", "the session was revoked and the app took \(seconds) s to leave the chat for the sign-in screen (limit \(limit) s)") }
            pause(2)  // the detection of the prefilled address runs now: it must not wipe the notice
            if tree()?.node(labelContains: "session expired") == nil {
                finding("auth", "the sign-in screen does not say the session expired (no notice 2 s after it appeared)")
            }
        }
        checkResponsive("sign-in screen after the session expired")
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
        let showsError = { self.tree()?.exists("chat.notice.error") == true || self.tree()?.exists("chat.error.retry") == true }
        var shown = wait(40, showsError)
        if !shown {
            // The failing call only happens once the session's agent is up (a cold start takes a minute on a loaded runner):
            // the card is owed once the server's turn is over.
            waitServerIdle(chat, timeout: Self.serverTurnBudget)
            shown = wait(30, showsError)
        }
        XCTAssertTrue(shown, "no error card after a provider error")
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
        // The turn is waited out from the moment it runs: the Stop button takes a moment to show on a slow runner, and a wait
        // for "no Stop button" that starts before it shows ends at once, with the turn still ahead.
        sendAndWait(marker("dropped midreset"))
        if !waitIdle(following: chat, 90) {
            finding("stale", "the turn is still 'running' after the provider dropped the stream, 90 s on and after the server's turn ended")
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
        // The gateway retries by itself for minutes ("waiting on provider — retrying in 3s", "Provider temporarily unavailable —
        // retrying automatically in 17s …"). The turn is not over, so the app must not call it finished; but a chat that only
        // keeps saying "working" under a half-written reply hides that nothing is coming: the retry has to be on screen.
        var status = ""
        // The server says so only once it has noticed the cut and its own retry failed: 40 s was too short on a starved CI runner,
        // where one REST call took 13 s. The retries go on for minutes, so the line is still there to be read.
        let surfaced = waitPaced(90) {
            status = self.tree()?.first("chat.status")?.label ?? ""
            return status.lowercased().contains("provider")
        }
        shot("provider-gone")
        note("status line while the provider is gone: \(status.isEmpty ? "none" : status)")
        if !surfaced {
            finding("stale", "the provider went away mid-turn and 90 s later the chat only says it is working: nothing about the provider retrying (status line: '\(status)')")
        }
        checkChatScreen("provider went away mid-turn")
        // The reader's way out is Stop; the turn ends at once and the chat is idle.
        if stopButton.exists { stopButton.tap() }
        _ = waitIdle(30)
        shot("provider-gone-stopped")
        checkIdle("provider gone, turn stopped")
        UXHost.stack("mock-start")
        pause(2)
        send(marker("recovered short"))
        _ = waitIdle(60)
        checkIdle("a send once the provider is back")
        checkMatchesServer(chat, "provider back")
    }

    func testRaggedStream() throws {
        let chat = startOnFixture("ragged-stream")
        sendAndWait(marker("ragged endless"))
        for sample in 0..<6 {
            pause(5)
            checkChatScreen("ragged stream sample \(sample)")
        }
        stopButton.tap()
        verifySettled(chat, "ragged stream stopped", timeout: 40)
    }
}
// swiftlint:enable line_length
