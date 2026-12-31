// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Odd content: very long messages, a huge reply, emoji, right-to-left text, a reply that is only code, an unbroken token.
@MainActor
final class UXContentTests: UXCase {
    func testVeryLongMessages() throws {
        try step("longMessageTyped") { try longMessageTyped() }
        try step("veryLongMessageFromOtherDevice") { try veryLongMessageFromOtherDevice() }
    }

    func testUnicodeAndRichContent() throws {
        try step("richRepliesEmojiRtlCodeBlankWide") { try richRepliesEmojiRtlCodeBlankWide() }
        try step("typedEmojiAndRtlMessages") { try typedEmojiAndRtlMessages() }
    }

    /// A block, bubble or cell never reaches past the window's edges.
    private func checkNoHorizontalOverflow(_ when: String) {
        guard let tree = tree() else { return }
        let w = tree.window
        for block in tree.assistantBlocks + tree.userBubbles where block.frame.width > 0 {
            if block.frame.maxX > w.maxX + 1 || block.frame.minX < w.minX - 1 {
                finding("overflow", "\(when): a block in \(block.row) \(fmt(block.frame)) extends past the window \(fmt(w))")
            }
        }
    }

    private func longMessageTyped() throws {
        let chat = startOnFixture("long-typed")
        let word = "alpha bravo charlie delta echo foxtrot "
        let long = String(repeating: word, count: 40) + marker("endmark")  // ~1.6k characters
        typeDraft(long)
        pause(1)
        shot("long-draft")
        guard let tree = tree(), let field = tree.first("composer.text") else { return XCTFail("no composer") }
        // The field grows to six lines and then scrolls: it must not eat the screen, and Send stays reachable.
        if field.frame.height > tree.window.height * 0.4 { finding("layout", "a long draft grew the composer field to \(Int(field.frame.height)) pt of a \(Int(tree.window.height)) pt screen") }
        checkLayout("long draft")
        checkKeyboard("long draft")
        if !(sendButton.exists && sendButton.isHittable) { finding("layout", "Send is not reachable with a long draft") }
        tapSendNow()
        pause(2)
        shot("long-sent")
        checkChatScreen("long message sent")
        checkNoHorizontalOverflow("long message sent")
        verifySettled(chat, "long message", unique: [marker("endmark")])
    }

    private func veryLongMessageFromOtherDevice() throws {
        let chat = startOnFixture("ten-k")
        let word = "alpha bravo charlie delta echo foxtrot golf hotel india juliet "
        let text = String(repeating: word, count: 160) + marker("tenk")  // about 10k characters
        let started = Date()
        UXHost.client("send", chat.storedID, text, "--wait", timeout: 120)
        waitServerIdle(chat)
        let arrived = wait(40) { self.shownUserTexts.contains { $0.contains(self.marker("tenk")) || $0.count > 500 } }
        note("a 10k-character message took \(Int(Date().timeIntervalSince(started))) s to show: \(arrived)")
        if !arrived { finding("sync", "a 10k-character message from another device never showed in the open chat") }
        pause(2)
        shot("ten-k")
        checkChatScreen("a 10k-character message")
        checkNoHorizontalOverflow("a 10k-character message")
        checkResponsive("a 10k-character message", limit: 1.5)
        // Scrolling through it stays responsive.
        for _ in 0..<3 { scroll(up: false) }
        checkResponsive("scrolling a 10k-character message", limit: 1.5)
        checkMatchesServer(chat, "a 10k-character message")
    }

    func testHugeReplyStreaming() throws {
        let chat = startOnFixture("huge-reply")
        sendAndWait(marker("big huge"))
        for sample in 0..<8 {
            pause(5)
            checkResponsive("huge reply stream, sample \(sample)", limit: 1.5)
            if sample == 3 {
                scroll(up: false)  // the reader looks back mid-stream: the jump button must offer the way down
                pause(1)
                shot("scrolled-up-mid-stream")
                let jumpShown = tree().map { t in t.first("chat.scrollToBottom").map { t.visible($0) } ?? false } ?? false
                if !jumpShown { finding("jump-button", "scrolled up in a streaming huge reply and no jump button is shown") }
            }
        }
        checkChatScreen("huge reply streaming")
        if app.buttons["chat.scrollToBottom"].exists, app.buttons["chat.scrollToBottom"].isHittable { app.buttons["chat.scrollToBottom"].tap() }
        verifySettled(chat, "huge reply", timeout: 120)
    }

    /// Several kinds of reply in a row: after each the screen holds its basic invariants and nothing overflows.
    private func richRepliesEmojiRtlCodeBlankWide() throws {
        let chat = startOnFixture("rich-replies")
        for (prompt, what) in [("emojireply", "emoji"), ("rtlreply", "right-to-left"), ("codeonly", "code only"), ("wideline", "an unbroken token"), ("blankreply", "a blank reply")] {
            send(marker(prompt))
            _ = waitRunning(8)
            _ = waitIdle(following: chat, 40)
            shot("reply-\(prompt)")
            checkIdle("after \(what)")
            checkChatScreen("after \(what)")
            checkNoHorizontalOverflow("after \(what)")
            if prompt == "blankreply" {
                note("a whitespace-only reply shows \(tree()?.assistantBlocks.last?.text.isEmpty == true ? "an empty block" : "no empty block")")
            }
        }
        checkMatchesServer(chat, "after the rich replies")
    }

    private func typedEmojiAndRtlMessages() throws {
        let chat = startOnFixture("typed-unicode")
        let messages = ["🎉 party 🥳 \(marker("emj"))", "مرحبا \(marker("rtl"))"]
        for text in messages {
            typeDraft(text)
            if sendButton.appears(4) { sendButton.tap() } else { finding("empty-send", "Send did not appear for '\(text)'") }
            _ = waitIdle(30, settle: 1.5)
        }
        shot("unicode")
        checkChatScreen("typed unicode")
        checkNoHorizontalOverflow("typed unicode")
        let stored = serverHistory(chat).filter { $0.role == "user" }.map(\.text)
        for text in messages where !stored.contains(where: { $0.contains(marker(text.contains("emj") ? "emj" : "rtl")) }) {
            finding("data-loss", "the typed message '\(text)' is missing on the server: \(stored.suffix(3))")
        }
        verifySettled(chat, "typed unicode")
    }
}
// swiftlint:enable line_length
