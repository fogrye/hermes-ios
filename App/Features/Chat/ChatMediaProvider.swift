import HermesChat
import HermesMarkdownUI
import SwiftUI

/// Shows the files an agent delivers with `MEDIA:/path` in its reply: the same chip as an attachment. A tap opens the file in
/// the file viewer, at the version of the turn the reply is in.
@MainActor
final class ChatMediaProvider: MarkdownMediaProviding {
    func mediaView(forPath path: String) -> AnyView {
        AnyView(
            MediaFileChip(path: path)
                .frame(maxWidth: .infinity, alignment: .leading)
        )
    }
}

/// The chip of one delivered file. It asks the environment which reply it is in (`markdownFiles.source`) and what a tap opens.
private struct MediaFileChip: View {
    let path: String

    @Environment(\.chatFiles) private var chatFiles
    @Environment(\.markdownFiles) private var files

    var body: some View {
        let name = (path as NSString).lastPathComponent
        FileAttachmentChip(attachment: MessageAttachment(kind: .file, path: path, name: name.isEmpty ? path : name)) {
            chatFiles?.openMedia(path, files?.source)
        }
    }
}
