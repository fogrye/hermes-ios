// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// Group chats (rooms) with bots replying while the user types, and attachments added and removed in a hurry.
@MainActor
final class UXGroupTests: UXCase {
    func testRoomsWhileBotsReply() throws {
        try step("botsReplyWhileTyping") { try botsReplyWhileTyping() }
        try step("roomRotationWhileBotsReply") { try roomRotationWhileBotsReply() }
    }

    /// Creates a room of two bots from the Bots tab and lands in it.
    private func makeRoom(_ name: String) {
        openTab("bots")
        let room = app.buttons["bots.new.room"].firstMatch
        XCTAssertTrue(room.appears(10), "no New Group Chat button on the Bots tab (the server offers no group chats?)")
        room.tap()
        let field = app.textFields["newRoom.name"].firstMatch
        XCTAssertTrue(field.appears(8), "the new room sheet did not open")
        field.tap()
        field.typeText(name)
        for bot in ["scout", "atlas"] {
            let pick = app.buttons["newRoom.bot.\(bot)"].firstMatch
            if pick.appears(4) { pick.tap() }
        }
        shot("new-room-sheet")
        app.buttons["newRoom.create"].tap()
        XCTAssertTrue(element("room.composer").appears(20), "the room did not open")
        pause(1.5)
    }

    private func botsReplyWhileTyping() throws {
        startIfNeeded()
        makeRoom("UX room \(runTag)")
        before()
        checkLayout("room opened")
        let first = marker("hello team short")
        let field = element("room.composer")
        type(first, into: field, "the room composer")
        app.buttons["room.send"].tap()
        // While the bots work, type the next message without sending it: the draft must survive their replies.
        pause(1.5)
        let draft = marker("draft in progress")
        type(draft, into: field, "the room composer (second message)")
        for sample in 0..<6 {
            pause(4)
            checkAlive("room sample \(sample)")
            checkKeyboard("room sample \(sample)")
            if let tree = tree(), let composer = tree.first("room.composer"), !(composer.value.contains(draft) || composer.label.contains(draft)) {
                finding("draft", "the half-typed draft vanished from the room composer while the bots replied (sample \(sample)): value '\(composer.value.prefix(40))'")
                break
            }
        }
        shot("room-replies")
        checkLayout("room with replies")
        let typing = tree()?.exists("room.typing") ?? false
        note("typing indicator still shown at the end: \(typing)")
        if !wait(60, { self.tree()?.exists("room.typing") != true && self.tree()?.exists("room.stop") != true }) {
            finding("stale", "the room still shows the bots as typing / working 60 s after the message")
        }
        checkAlive("room settled")
    }

    private func roomRotationWhileBotsReply() throws {
        startIfNeeded()
        makeRoom("UX roomrot \(runTag)")
        type(marker("rotate short"), into: element("room.composer"), "the room composer")
        app.buttons["room.send"].tap()
        for turn in 0..<2 {
            rotate(landscape: true)
            checkAlive("room landscape \(turn)")
            checkLayout("room landscape \(turn)")
            rotate(landscape: false)
            checkLayout("room portrait \(turn)")
        }
        shot("room-after-rotations")
    }
}
// swiftlint:enable line_length
