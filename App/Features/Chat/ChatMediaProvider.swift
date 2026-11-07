import HermesChat
import HermesMarkdownUI
import SwiftUI

/// Shows the files an agent delivers with `MEDIA:/path` in its reply: the same chip as an attachment (fetched through
/// `/api/files/read` when tapped, previewed in Quick Look). Pictures show their thumbnail, loaded through `/api/media`
/// when the host allows it, with the chip as the way to open the original.
@MainActor
final class ChatMediaProvider: MarkdownMediaProviding {
    private unowned let images: MediaImageLoader

    init(images: MediaImageLoader) {
        self.images = images
    }

    func mediaView(forPath path: String) -> AnyView {
        let name = (path as NSString).lastPathComponent
        let attachment = MessageAttachment(kind: .file, path: path, name: name.isEmpty ? path : name)
        return AnyView(
            FileAttachmentChip(attachment: attachment, images: images)
                .frame(maxWidth: .infinity, alignment: .leading)
        )
    }
}
