import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// Shows the files an agent delivers with `MEDIA:/path` in its reply (the same chip as an attachment; a tap opens the file in
/// the file viewer, at the version of the turn the reply is in) and the targets of its `::preview{file="…"}` directives
/// (`PreviewDirectiveView`: an HTML file of the host as a live page, any other file as the same chip, an address as a link).
@MainActor
final class ChatMediaProvider: MarkdownMediaProviding {
    private let dashboard: any DashboardServicing
    private let profile: String?

    init(dashboard: any DashboardServicing, profile: String? = nil) {
        self.dashboard = dashboard
        self.profile = profile
    }

    func mediaView(forPath path: String) -> AnyView {
        AnyView(
            MediaFileChip(path: path)
                .frame(maxWidth: .infinity, alignment: .leading)
        )
    }

    func previewView(forFile file: String, pageHeight: CGFloat, isStreaming: Bool) -> AnyView {
        AnyView(
            PreviewDirectiveView(
                file: file, pageHeight: pageHeight, isStreaming: isStreaming, dashboard: dashboard, profile: profile
            )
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
