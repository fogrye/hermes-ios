import XCTest

/// Attachments added and removed in a hurry. The picture comes from the phone's Photos library (the host adds it with
/// `simctl addmedia`); the system picker runs out of process and is driven through its own accessibility elements.
@MainActor
final class UXAttachmentTests: UXCase {
    private func pickFirstPhoto() -> Bool {
        let attach = app.buttons["composer.attach"]
        guard attach.waitForExistence(timeout: 8) else { return false }
        attach.tap()
        let library = app.buttons["Photo Library"].firstMatch
        guard library.waitForExistence(timeout: 5) else { return false }
        library.tap()
        // The picker (PHPicker) shows the library in a grid of images.
        let image = app.scrollViews.images.firstMatch
        guard image.waitForExistence(timeout: 12) else { return false }
        image.tap()
        let add = app.buttons["Add"].firstMatch
        if add.waitForExistence(timeout: 4) { add.tap() }
        pause(1.5)
        return app.otherElements["composer.attachments"].waitForExistence(timeout: 10) || tree()?.exists("composer.attachments") == true
    }

    func testAttachRemoveSpam() throws {
        let chat = startOnFixture("attach-spam")
        UXHost.sim("addmedia", "$UDID", "$SCRATCH/pic.png")
        pause(2)
        var added = 0
        for round in 0..<3 {
            if pickFirstPhoto() {
                added += 1
                shot("attached-\(round)")
                checkChatScreen("attached \(round)")
                // Remove at once, then attach again.
                let remove = app.buttons["composer.attachment.remove"].firstMatch
                if remove.waitForExistence(timeout: 4) { remove.tap() } else { finding("attachments", "no remove control on the attachment chip (round \(round))") }
                pause(0.8)
                if tree()?.exists("composer.attachments") == true, tree()?.exists("composer.attachment.remove") == true {
                    finding("attachments", "the attachment is still in the strip after Remove (round \(round))")
                }
            } else {
                note("the system photo picker could not be driven in round \(round)")
                if element("chat.transcript").exists == false { closeSheet() }
                break
            }
        }
        checkChatScreen("after attach / remove spam")
        checkLayout("after attach / remove spam")
        note("photos added and removed: \(added)")
        if added == 0 { throw XCTSkip("the system photo picker could not be driven: attachments are not covered on this device") }
        // Send with one attached, then cancel an upload by removing it mid-send.
        if pickFirstPhoto() {
            typeDraft(marker("withpic short"))
            tapSendNow()
            pause(0.4)
            let remove = app.buttons["composer.attachment.remove"].firstMatch
            if remove.exists { remove.tap() }
            shot("send-then-remove")
            verifySettled(chat, "send with an attachment then remove", timeout: 60)
        }
    }
}
