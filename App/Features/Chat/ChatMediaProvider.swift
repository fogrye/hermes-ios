import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// Shows the files an agent delivers with `MEDIA:/path` in its reply (a picture as the picture, animated when it is; any other
/// file as the same chip an attachment is; a tap opens the file in the file viewer, at the version of the turn the reply is
/// in) and the targets of its `::preview{file="…"}` directives (`PreviewDirectiveView`: an HTML file of the host as a live
/// page, a picture as the picture, any other file as the same chip, an address as a link).
@MainActor
final class ChatMediaProvider: MarkdownMediaProviding {
    private let dashboard: any DashboardServicing
    private let profile: String?
    /// The chat's picture loader, which made this provider (so it does not own it).
    private weak var images: MediaImageLoader?

    init(dashboard: any DashboardServicing, profile: String? = nil, images: MediaImageLoader? = nil) {
        self.dashboard = dashboard
        self.profile = profile
        self.images = images
    }

    func mediaView(forPath path: String) -> AnyView {
        AnyView(
            MediaFileChip(path: path, images: images)
                .frame(maxWidth: .infinity, alignment: .leading)
        )
    }

    func previewView(forFile file: String, pageHeight: CGFloat, isStreaming: Bool) -> AnyView {
        AnyView(
            PreviewDirectiveView(
                file: file, pageHeight: pageHeight, isStreaming: isStreaming, dashboard: dashboard, profile: profile, images: images
            )
        )
    }
}

/// A picture a reply delivers, in the reply: the thumbnail the pictures of the chat are drawn with (a box that is final in the
/// first frame, a spinner until the bytes are there, the animation when the file is one) and its menu; a tap opens the viewer.
struct DeliveredPicture: View {
    /// What reaches the host as a picture: the types `GET /api/media` serves that the system draws. Others stay file chips.
    nonisolated static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp"]
    /// The long side of the thumbnail in a reply, in points.
    nonisolated static let side: CGFloat = 280

    /// The absolute host path of `raw` when it names a picture (relative paths against the chat's folder); `nil` otherwise.
    nonisolated static func hostPath(_ raw: String, folder: String?) -> String? {
        guard extensions.contains(FilePaths.extension(of: FilePaths.name(of: raw))) else { return nil }
        return ArtifactDerivation.resolvedPath(raw, cwd: folder)
    }

    let path: String
    let images: MediaImageLoader
    let open: () -> Void

    var body: some View {
        let attachment = MessageAttachment(kind: .image, path: path, name: FilePaths.name(of: path))
        AttachmentThumbnail(attachment: attachment, images: images, maxSide: Self.side, onOpen: open)
            .imageMenu(attachment: attachment, images: images, maxSide: Self.side)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The chip of one delivered file; a picture is drawn as the picture. It asks the environment which reply it is in
/// (`markdownFiles.source`) and what a tap opens.
private struct MediaFileChip: View {
    let path: String
    let images: MediaImageLoader?

    @Environment(\.chatFiles) private var chatFiles
    @Environment(\.markdownFiles) private var files

    var body: some View {
        let open: () -> Void = { chatFiles?.openMedia(path, files?.source) }
        if let images, let absolute = DeliveredPicture.hostPath(path, folder: chatFiles?.folder) {
            DeliveredPicture(path: absolute, images: images, open: open)
        } else {
            let name = (path as NSString).lastPathComponent
            FileAttachmentChip(attachment: MessageAttachment(kind: .file, path: path, name: name.isEmpty ? path : name), open: open)
        }
    }
}
