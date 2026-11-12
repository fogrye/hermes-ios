import Foundation
import HermesCore
import HermesMedia

/// What another app shared into this group chat: the text and links go into the composer's field and the files become
/// attachments, so everything can still be edited; "Send" in the share sheet sends it once the files are read. The room
/// takes a share when its screen is made and also while it is open (`ShareInbox.attach`), so what the user had in the
/// composer then (text, files) is theirs and stays in it.
extension RoomViewModel: ShareReceiving {
    /// `finished` runs when the files are read (or failed) so the staged copies can go.
    func prefill(with share: ShareInbox.Prefill, finished: @escaping @MainActor () -> Void) {
        let held = draft
        let heldFiles = attachments
        let heldReply = replyTarget
        let loads = share.files.map { file in
            { @concurrent @Sendable () async throws -> PendingAttachment in
                try AttachmentLoader.load(sharedFileAt: file.url, filename: file.filename)
            }
        }
        guard share.autoSend else {
            draft = ChatViewModel.merged(held, share.text)
            let task = attach(inOrder: loads)
            Task {
                await task.value
                finished()
            }
            return
        }
        // Sent on its own: what was typed or attached in this group chat earlier stays in the composer, and the share
        // starts a topic of its own.
        draft = share.text
        attachments = []
        cancelThreadReply()
        let task = attach(inOrder: loads)
        Task {
            await task.value
            finished()
            // A file that was not taken stays in the composer for the user to see.
            guard attachmentError == nil, let id = queueDraft() else {
                draft = ChatViewModel.merged(held, draft)
                attachments = heldFiles + attachments
                restoreThreadReply(heldReply)
                return
            }
            draft = held
            attachments = heldFiles
            restoreThreadReply(heldReply)
            await deliver(id)
        }
    }

    private func restoreThreadReply(_ target: RoomReplyTarget?) {
        if let target { replyInThread(target.threadID, excerpt: target.excerpt) }
    }
}
