import Foundation
import HermesCore
import HermesMedia

/// What another app shared into this chat: the text and links go into the composer's field and the files become
/// attachments, so everything can still be edited; "Send" in the share sheet sends it once the files are loaded. The chat
/// takes a share when its screen is made and also while it is open (`ShareInbox.attach`), so what the user had in the
/// composer then (text, files) is theirs and stays in it.
extension ChatViewModel: ShareReceiving {
    /// `finished` runs when the files are loaded (or failed) so the staged copies can go.
    func prefill(with share: ShareInbox.Prefill, finished: @escaping @MainActor () -> Void) {
        let held = composer.draft
        let heldFiles = composer.attachments
        let loads = share.files.map { file in
            { @concurrent @Sendable () async throws -> PendingAttachment in
                try AttachmentLoader.load(sharedFileAt: file.url, filename: file.filename)
            }
        }
        guard share.autoSend else {
            composer.draft = Self.merged(held, share.text)
            let task = composer.attach(inOrder: loads)
            Task {
                await task.value
                finished()
            }
            return
        }
        // Sent on its own: what was typed or attached in this chat earlier stays in the composer.
        composer.draft = share.text
        heldFiles.forEach { composer.removeAttachment(id: $0.id) }
        let task = composer.attach(inOrder: loads)
        Task {
            await task.value
            finished()
            // A file that failed or text that would run as a slash command stays in the composer for the user to see.
            guard composer.attachmentError == nil, !composer.draftIsCommand, composer.isSendEnabled else {
                composer.draft = Self.merged(held, composer.draft)
                if !heldFiles.isEmpty { composer.restore(text: "", attachments: heldFiles) }
                return
            }
            send()
            composer.draft = held
            if !heldFiles.isEmpty { composer.restore(text: "", attachments: heldFiles) }
        }
    }

    /// The text already in the field, a blank line, the shared text.
    nonisolated static func merged(_ existing: String, _ shared: String) -> String {
        let typed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let added = shared.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return shared }
        if added.isEmpty || typed.contains(added) { return existing }
        return existing.trimmingCharacters(in: .newlines) + "\n\n" + shared
    }
}
