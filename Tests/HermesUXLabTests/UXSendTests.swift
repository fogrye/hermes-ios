// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Hurried and clumsy use of Send, Stop, Regenerate, Approve, the queue, steering, edit and branch.
@MainActor
final class UXSendTests: UXCase {
    func testTapSpamOnSend() throws {
        try step("doubleTapSend") { try doubleTapSend() }
        try step("tripleTapSend") { try tripleTapSend() }
    }

    func testStopBurstsAndWhatFollows() throws {
        try step("tripleTapStop") { try tripleTapStop() }
        try step("stopThenSendAtOnce") { try stopThenSendAtOnce() }
        try step("stopThenRegenerate") { try stopThenRegenerate() }
    }

    func testRegenerateAndApprovalBursts() throws {
        try step("regenerateTripleTap") { try regenerateTripleTap() }
        try step("approvalTripleTap") { try approvalTripleTap() }
        try step("approvalDenyThenAllow") { try approvalDenyThenAllow() }
    }

    func testQueueSteerAndDraftDuringATurn() throws {
        try step("queueThreeThenStop") { try queueThreeThenStop() }
        try step("steerThenStop") { try steerThenStop() }
        try step("draftDuringTurnThenStop") { try draftDuringTurnThenStop() }
    }

    func testQuickSendsAndOddInput() throws {
        try step("sendThenImmediateSecondSend") { try sendThenImmediateSecondSend() }
        try step("emptyishMessages") { try emptyishMessages() }
    }

    func testEditAndBranchWhileStreaming() throws {
        try step("editAndResendWhileStreaming") { try editAndResendWhileStreaming() }
        try step("branchWhileStreaming") { try branchWhileStreaming() }
    }

    /// Settled: idle, basic layout, no duplicates, and the screen is what the server stored.
    private func verify(_ chat: UXChat, _ when: String, unique: [String] = [], allowQueue: Bool = false) {
        _ = waitIdle()
        checkSettledScreen(chat, when, unique: unique, allowQueue: allowQueue)
    }

    // MARK: Send

    private func doubleTapSend() throws {
        let chat = startOnFixture("double-tap-send")
        let text = marker("dbl drip")
        typeDraft(text)
        burstTap(sendButton, 2)
        pause(1.5)
        checkChatScreen("after the double tap")
        if tree()?.exists("chat.reply.stopped") == true {
            finding("accidental-stop", "a double tap on Send stopped the turn: the second tap landed on the Stop button that replaced Send")
        }
        if tree()?.exists("composer.recording") == true {
            finding("accidental-dictation", "a double tap on Send started a voice recording (the second tap landed on the microphone that replaced Send)")
            if app.buttons["composer.record.cancel"].exists { app.buttons["composer.record.cancel"].tap() }
        }
        verify(chat, "double-tap send settled", unique: [text])
        let sent = serverHistory(chat).filter { $0.role == "user" && $0.text.contains(text) }
        if sent.count != 1 { finding("server-match", "the server stored the message \(sent.count) times after a double tap") }
    }

    private func tripleTapSend() throws {
        let chat = startOnFixture("triple-tap-send")
        let text = marker("tpl drip")
        typeDraft(text)
        burstTap(sendButton, 3)
        pause(1.5)
        checkChatScreen("after the triple tap")
        if tree()?.exists("chat.reply.stopped") == true {
            finding("accidental-stop", "a triple tap on Send stopped the turn")
        }
        if app.otherElements["composer.recording"].exists || tree()?.exists("composer.recording") == true {
            finding("accidental-dictation", "a triple tap on Send started a voice recording (the third tap landed on the microphone)")
        }
        verify(chat, "triple-tap send settled", unique: [text])
        let sent = serverHistory(chat).filter { $0.role == "user" && $0.text.contains(text) }
        if sent.count != 1 { finding("server-match", "the server stored the message \(sent.count) times after a triple tap") }
    }

    private func sendThenImmediateSecondSend() throws {
        let chat = startOnFixture("two-quick-sends")
        let a = marker("first drip"), b = marker("second short")
        typeDraft(a)
        tapSendNow()
        typeDraft(b)  // while the first turn runs
        tapSendNow()
        pause(1)
        checkChatScreen("two quick sends")
        // The second message went into the running turn (or ran as the next one): its "Steering…" / "Queued" caption goes when the
        // app has read the stored rows, which on a loaded server takes seconds after the turn ended. A caption that never goes
        // is the finding below, when `checkIdle` still sees it.
        _ = waitIdle()
        _ = wait(30) { !(self.tree()?.exists("chat.delivery.steering") ?? false) && !(self.tree()?.exists("chat.delivery.queued") ?? false) }
        verify(chat, "two quick sends settled", unique: [a, b])
        let rows = serverHistory(chat).filter { $0.role == "user" }.map(\.text)
        if !rows.contains(where: { $0.contains(a) }) || !rows.contains(where: { $0.contains(b) }) {
            finding("data-loss", "a message of two quick sends is missing from the server's history: \(rows.suffix(3))")
        }
    }

    // MARK: Stop

    private func tripleTapStop() throws {
        let chat = startOnFixture("triple-tap-stop")
        let repliesBefore = tree()?.assistantBlocks.count ?? 0
        sendAndWait(marker("stoptest hold"))
        XCTAssertTrue(isRunning, "the held turn is not running")
        // The held turn streams one chunk and then waits for Stop. "Response stopped" is a caption of the reply the turn wrote: a
        // turn stopped before its first chunk has none to carry it, and the app marks nothing then (as Desktop does). Stop shows
        // as soon as the message is on its way, seconds before the first chunk on a loaded runner: wait for the reply.
        let hasReply = wait(120) { (self.tree()?.assistantBlocks.count ?? 0) > repliesBefore }
        if !hasReply { note("the held turn wrote no reply within 120 s: stopped without one") }
        burstTap(stopButton, 3)
        pause(2)
        if let alert = systemAlert() {
            finding("accidental-dictation", "a triple tap on Stop raised a system prompt (\(alert)): the later taps landed on the microphone that replaces Stop")
            dismissSystemAlert()
        } else if tree()?.exists("composer.recording") == true || tree()?.exists("composer.recorder") == true {
            finding("accidental-dictation", "a triple tap on Stop started a voice recording (the later taps landed on the microphone that replaces Stop)")
        }
        checkChatScreen("after the stop burst")
        // The caption comes with the end of the turn (the gateway's answer to the interrupt, which is not due within a fixed
        // pause on a loaded runner): count it once the turn is over.
        verify(chat, "stop burst settled")
        let notices = Set((tree()?.all("chat.reply.stopped") ?? []).map { $0.row ?? "\($0.frame)" }).count
        if notices > 1 || (hasReply && notices == 0) { finding("duplicate", "\(notices) Stopped notices after one stop") }
        // The chat still works.
        send(marker("after-stop short"))
        _ = waitIdle(40)
        checkIdle("a send after the stop burst")
    }

    private func stopThenSendAtOnce() throws {
        let chat = startOnFixture("stop-then-send")
        sendAndWait(marker("held hold"))
        stopButton.tap()
        _ = wait(10) { !self.stopButton.exists }
        let follow = marker("follow short")
        typeDraft(follow)
        tapSendNow()
        pause(1)
        checkChatScreen("stop then send")
        verify(chat, "stop then send settled", unique: [follow])
        let rows = serverHistory(chat).filter { $0.role == "user" }.map(\.text)
        if !rows.contains(where: { $0.contains(follow) }) { finding("data-loss", "the message sent right after the stop never reached the server: \(rows.suffix(3))") }
    }

    private func stopThenRegenerate() throws {
        let chat = startOnFixture("stop-then-regenerate")
        sendAndWait(marker("held hold"))
        stopButton.tap()
        _ = waitIdle(20)
        let regenerate = app.buttons["chat.turn.regenerate"].firstMatch
        if regenerate.appears(6), regenerate.isEnabled {
            regenerate.tap()
            pause(1.5)
        } else {
            note("no enabled Regenerate after a stopped turn: \(regenerate.exists ? "disabled" : "absent")")
        }
        checkChatScreen("stop then regenerate")
        // The regenerated turn is the held prompt again: stop it so the chat ends idle.
        if isRunning { stopButton.tap() }
        verify(chat, "stop then regenerate settled")
    }

    private func regenerateTripleTap() throws {
        let chat = startOnFixture("regenerate-burst")
        let before = serverHistory(chat).filter { $0.role == "user" }.count
        let regenerate = app.buttons["chat.turn.regenerate"].firstMatch
        XCTAssertTrue(regenerate.appears(10), "no Regenerate on the finished turn")
        burstTap(regenerate, 3)
        pause(1.5)
        checkChatScreen("regenerate burst")
        verify(chat, "regenerate burst settled")
        let rows = serverHistory(chat)
        let users = rows.filter { $0.role == "user" }.count
        let replies = rows.filter { $0.role == "assistant" && !$0.text.isEmpty }.count
        if users != before { finding("duplicate", "regenerate ×3 left \(users) user rows on the server (was \(before))") }
        if replies != 1 { finding("duplicate", "regenerate ×3 left \(replies) assistant replies on the server for one question") }
    }

    // MARK: Approvals

    private func approvalTripleTap() throws {
        let chat = startOnFixture("approval-burst")
        sendAndWait(marker("approve please"))
        let allow = app.buttons["approval.once"].firstMatch
        XCTAssertTrue(allow.appears(Self.cardBudget), "the approval card never showed")
        checkChatScreen("approval card shown")
        checkKeyboard("approval card shown")
        burstTap(allow, 3)
        pause(2)
        checkChatScreen("after the approval burst")
        XCTAssertTrue(wait(60) { self.tree()?.exists("approval.once") == false }, "the approval card never went away")
        let answered = tree()?.all("chat.request.answered").count ?? 0
        if answered > 1 { finding("duplicate", "\(answered) answered markers after one approval") }
        verify(chat, "approval burst settled")
    }

    private func approvalDenyThenAllow() throws {
        let chat = startOnFixture("approval-deny-allow")
        sendAndWait(marker("approve please"))
        let deny = app.buttons["approval.deny"].firstMatch
        XCTAssertTrue(deny.appears(Self.cardBudget), "the approval card never showed")
        let allow = app.buttons["approval.once"].firstMatch
        deny.tap()
        if allow.exists, allow.isHittable { allow.tap() }  // a card that is still there after Deny
        pause(2)
        checkChatScreen("deny then allow")
        verify(chat, "deny then allow settled")
    }

    // MARK: Queue and steer

    private func queueThreeThenStop() throws {
        let chat = startOnFixture("queue-three-stop")
        sendAndWait(marker("queuehost hold"))
        let queued = (1...3).map { marker("queued\($0) short") }
        for text in queued {
            typeDraft(text)
            if !addToQueue() { finding("queue", "Add to Queue is missing or disabled in Send's long-press menu while a turn runs and the field has text") }
            pause(0.5)
        }
        shot("queued")
        checkChatScreen("three queued")
        let strip = tree()?.exists("composer.queue") ?? false
        if !strip { finding("queue", "three messages were queued but no queue strip is shown") }
        stopButton.tap()
        pause(3)
        checkChatScreen("queue after stop")
        shot("queue-after-stop")
        // What happens to the queue after a stop is the app's call; it must be resolved one way or the other, never both.
        let resume = app.buttons["composer.queue.resume"]
        if resume.exists { resume.tap(); pause(1) }
        _ = waitIdle(60)
        let stuck = tree()?.exists("composer.queue") ?? false
        if stuck { note("the queue strip is still shown after the stop and the idle wait: " + (tree()?.node(labelContains: "Queued")?.label ?? "")) }
        let rows = serverHistory(chat).filter { $0.role == "user" }.map(\.text)
        for text in queued {
            let n = rows.filter { $0.contains(text) }.count
            let onScreen = shownUserTexts.filter { $0.contains(text) }.count
            if n > 1 || onScreen > 1 { finding("duplicate", "the queued message '\(text)' is stored \(n) times and shown \(onScreen) times") }
        }
        checkIdle("queue after stop and wait", allowQueue: true)
        checkMatchesServer(chat, "queue after stop")
    }

    private func steerThenStop() throws {
        let chat = startOnFixture("steer-then-stop")
        sendAndWait(marker("steerhost hold"))
        let steer = marker("steer short")
        typeDraft(steer)
        tapSendNow()  // Send While Working: delivers now
        pause(1.5)
        shot("steering")
        let badge = tree()?.exists("chat.delivery.steering") ?? false
        note("steering badge shown: \(badge)")
        if stopButton.exists { stopButton.tap() } else if let tree = tree(), tree.exists("composer.stop") { app.buttons["composer.stop"].tap() }
        pause(3)
        checkChatScreen("steer then stop")
        verify(chat, "steer then stop settled", unique: [steer])
    }

    /// A draft typed during a turn must not take Stop away (README: busy sending is Send plus its Add to Queue menu), and typing it
    /// must not move or resize the field.
    private func draftDuringTurnThenStop() throws {
        let chat = startOnFixture("draft-then-stop")
        sendAndWait(marker("drafthost hold"))
        XCTAssertTrue(stopButton.appears(10), "no Stop while the turn runs")
        let emptyField = composerField.frame
        let emptyStop = stopButton.frame
        shot("busy-empty")
        typeDraft(marker("unsent draft"))
        pause(0.8)
        shot("busy-with-draft")
        if !sendButton.exists { finding("composer", "no Send while a turn runs and the field has text") }
        guard stopButton.exists else { return finding("composer", "Stop disappeared while the field has text during a turn") }
        if abs(composerField.frame.width - emptyField.width) > 1 || abs(composerField.frame.minX - emptyField.minX) > 1 {
            finding("layout", "the field changed from \(emptyField) to \(composerField.frame) when the draft was typed during a turn")
        }
        if stopButton.frame.width < 36 || stopButton.frame.height < 36 {
            finding("tap-target", "Stop with a draft is \(stopButton.frame.size)")
        }
        note("Stop frame: empty field \(emptyStop), with a draft \(stopButton.frame); Send \(sendButton.frame)")
        stopButton.tap()
        pause(3)
        checkChatScreen("draft then stop")
        XCTAssertTrue(waitIdle(30), "the turn did not end after Stop with a draft")
        let draft = composerField.value as? String ?? ""
        if !draft.contains("unsent draft") { finding("draft", "Stop cleared the draft: '\(draft)'") }
        verify(chat, "draft then stop settled")
    }

    // MARK: Edit and branch while streaming

    private func editAndResendWhileStreaming() throws {
        let chat = startOnFixture("edit-while-streaming")
        sendAndWait(marker("editsrc hold"))  // a turn that runs until it is stopped
        XCTAssertTrue(isRunning, "the held turn is not running")
        dragKeyboardAway()
        let edit = holdFirstMessage()
        // Dimmed while a turn runs (`UserMessageMenu`): a rewind needs an idle chat.
        if edit.isEnabled { finding("edit", "Edit & Resend can be tapped while a reply is running") }
        shot("menu-while-streaming")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.6)).tap()
        XCTAssertTrue(wait(5) { !edit.exists }, "a tap beside the message menu did not close it")
        XCTAssertTrue(isRunning, "opening and closing the message menu ended the turn")
        checkChatScreen("message menu closed while streaming")
        stopButton.tap()
        XCTAssertTrue(waitIdle(40), "the turn did not end after Stop")

        XCTAssertTrue(holdFirstMessage().isEnabled, "Edit & Resend is still dimmed once the turn was stopped")
        edit.tap()
        XCTAssertTrue(element("composer.edit").appears(5), "Edit & Resend did not open the message in the composer")
        checkChatScreen("edit started after a stop")
        checkKeyboard("edit started after a stop")
        let edited = marker("edited short")
        composerField.typeText(" " + edited)
        XCTAssertTrue(sendButton.appears(5), "no Send while editing")
        sendButton.tap()
        // A message was sent after the edited one and goes with it: the app asks first.
        let confirm = app.buttons["chat.confirm"].firstMatch
        XCTAssertTrue(confirm.appears(5), "the app did not ask before removing the newer message")
        confirm.tap()
        pause(2)
        checkChatScreen("after edit & resend")
        verify(chat, "edit after a stop settled")
        // The edit replaces the first message and drops everything after it.
        let stored = serverHistory(chat).filter { $0.role == "user" }.map(\.text)
        if stored.count != 1 || stored.first?.contains(edited) != true {
            finding("data-loss", "after editing the first message the server holds \(stored), not only the edited one")
        }
    }

    /// Opens the hold menu of the chat's first message and returns its Edit & Resend item.
    private func holdFirstMessage() -> XCUIElement {
        let first = app.otherElements["chat.message.user"].firstMatch
        XCTAssertTrue(first.appears(10), "no user bubble")
        first.press(forDuration: 1.0)
        let edit = app.buttons["chat.message.edit"].firstMatch
        XCTAssertTrue(edit.appears(5), "holding a message showed no menu")
        return edit
    }

    private func branchWhileStreaming() throws {
        _ = startOnFixture("branch-while-streaming")
        sendAndWait(marker("branchsrc drip"))
        let branch = app.buttons["chat.turn.branch"].firstMatch
        if branch.appears(5), branch.isHittable {
            branch.tap()
            pause(2.5)
            shot("after-branch")
            checkChatScreen("after branching while streaming")
            // A branch opens in a new chat screen; back to the original, which must still be coherent.
            goBack()
            pause(1.5)
        } else {
            note("no Branch action visible while the next turn streams")
        }
        if element("chat.transcript").exists { checkChatScreen("back on the original chat") }
        if isRunning { stopButton.tap() }
        _ = waitIdle(40)
        checkAlive("branch while streaming end")
    }

    // MARK: Odd input

    private func emptyishMessages() throws {
        let chat = startOnFixture("emptyish")
        let users = serverHistory(chat).filter { $0.role == "user" }.count
        // Spaces and newlines only: Send must not offer itself, and nothing blank may be sent.
        typeDraft("   \n  \n ")
        pause(0.5)
        if sendButton.exists && sendButton.isEnabled { finding("empty-send", "Send is enabled for a whitespace-only draft") }
        let spaces = marker("spaced short")
        // Leading and trailing whitespace around real text is trimmed.
        composerField.typeText(spaces + "   \n")
        pause(0.4)
        let send = settledSendButton()
        if send.exists { send.tap() }
        _ = waitIdle(30)
        let rows = serverHistory(chat).filter { $0.role == "user" }
        if rows.count != users + 1 { finding("empty-send", "whitespace + text sent \(rows.count - users) messages (expected 1)") }
        if let last = rows.last, last.text != last.text.trimmingCharacters(in: .whitespacesAndNewlines) { finding("empty-send", "the stored message keeps its blank edges: \(last.text.debugDescription)") }
        // A single full stop and a single emoji are real messages.
        for tiny in [".", "🙂"] {
            typeDraft(tiny)
            if sendButton.appears(3) { sendButton.tap() } else { finding("empty-send", "Send is missing for the one-character message \(tiny)") }
            _ = waitIdle(30)
        }
        verify(chat, "empty-ish messages settled")
        let blanks = (tree()?.userBubbles ?? []).filter { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if !blanks.isEmpty { finding("blank-row", "\(blanks.count) empty user bubble(s) on screen") }
    }
}
// swiftlint:enable line_length
