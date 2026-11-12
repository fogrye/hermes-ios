import Foundation
import HermesCore
import HermesMedia

/// What another app shared into this group chat: the text and links go into the composer's field and the files become
/// attachments, so everything can still be edited; "Send" in the share sheet sends it once the files are read.
extension RoomViewModel {
    /// `finished` runs when the files are read (or failed) so the staged copies can go.
    func prefill(with share: ShareInbox.Prefill, finished: @escaping @MainActor () -> Void) {
        let held = draft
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
        // Sent on its own: what was typed in this group chat earlier stays in the field.
        draft = share.text
        let task = attach(inOrder: loads)
        Task {
            await task.value
            finished()
            // A file that was not taken stays in the composer for the user to see.
            guard attachmentError == nil, let id = queueDraft() else {
                draft = ChatViewModel.merged(held, draft)
                return
            }
            draft = held
            await deliver(id)
        }
    }
}
