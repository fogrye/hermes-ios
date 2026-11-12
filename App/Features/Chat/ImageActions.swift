import HermesChat
import HermesMedia
import ImageIO
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// The actions every picture of the transcript offers, in the same order and under the same names in the long-press menu
/// of a thumbnail and in the full-screen viewer's toolbar: Copy, Save to Photos, Share.
@MainActor
enum ImageActions {
    /// Puts the picture on the pasteboard.
    static func copy(_ attachment: MessageAttachment, images: MediaImageLoader) async -> ToastMessage {
        copy(data: await images.originalData(for: attachment))
    }

    /// Puts the picture in `data` on the pasteboard. An animated one goes as its own bytes (a paste keeps it moving), with the
    /// still as a PNG for what only reads pictures.
    static func copy(data: Data?) -> ToastMessage {
        guard let data, let image = UIImage(data: data) else { return .error("Couldn't load the image.") }
        if AnimationReader.info(of: data) != nil, let source = CGImageSourceCreateWithData(data as CFData, nil),
           let type = CGImageSourceGetType(source) as String? {
            var item: [String: Any] = [type: data]
            if let still = image.pngData() { item[UTType.png.identifier] = still }
            UIPasteboard.general.setItems([item])
        } else {
            UIPasteboard.general.image = image
        }
        return .info("Image copied")
    }

    /// Adds the picture to the photo library (add-only access: `NSPhotoLibraryAddUsageDescription`).
    static func save(_ attachment: MessageAttachment, images: MediaImageLoader) async -> ToastMessage {
        await save(data: await images.originalData(for: attachment))
    }

    /// Adds the picture in `data` to the photo library.
    static func save(data: Data?) async -> ToastMessage {
        guard let data else { return .error("Couldn't load the image.") }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            return .error("Allow Hermes to add photos in Settings to save pictures.")
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return .info("Saved to Photos")
        } catch {
            return .error("Couldn't save the image: \(error.localizedDescription)")
        }
    }
}

/// A picture handed to the share sheet as a file named like the attachment; the bytes are loaded when the sheet asks.
nonisolated struct SharedImage: Transferable {
    let attachment: MessageAttachment
    let images: MediaImageLoader

    enum Failure: Error { case unavailable }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .image) { shared in
            guard let data = await shared.images.originalData(for: shared.attachment) else { throw Failure.unavailable }
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: Self.fileName(for: shared.attachment, data: data))
            try data.write(to: file)
            return SentTransferredFile(file)
        }
    }

    /// The attachment's name with the extension of what the bytes really are.
    static func fileName(for attachment: MessageAttachment, data: Data) -> String {
        let base = (attachment.name as NSString).deletingPathExtension
        let name = base.isEmpty ? "image" : base
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let identifier = CGImageSourceGetType(source),
              let ext = UTType(identifier as String)?.preferredFilenameExtension
        else { return attachment.name.isEmpty ? "image" : attachment.name }
        return "\(name).\(ext)"
    }
}

/// Copy / Save to Photos / Share of one picture as menu items (the thumbnail's long-press menu).
struct ImageMenuItems: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader
    /// The pixel size the thumbnail was loaded at: its cached image is what the share sheet shows beside the file name.
    let previewPixels: CGFloat
    @Environment(\.showToast) private var showToast

    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") {
            Task { showToast(await ImageActions.copy(attachment, images: images)) }
        }
        .accessibilityIdentifier("chat.image.copy")
        Button("Save to Photos", systemImage: "square.and.arrow.down") {
            Task { showToast(await ImageActions.save(attachment, images: images)) }
        }
        .accessibilityIdentifier("chat.image.save")
        ShareLink(item: SharedImage(attachment: attachment, images: images), preview: sharePreview) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .accessibilityIdentifier("chat.image.share")
    }

    private var sharePreview: SharePreview<Image, Never> {
        SharePreview(attachment.name, image: Image(uiImage: images.cachedImage(for: attachment, maxPixel: previewPixels) ?? UIImage()))
    }
}

/// What the system lifts above a picture's menu: the picture itself at its own proportions.
private struct ImageMenuPreview: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader
    let pixels: CGFloat

    var body: some View {
        if let image = images.cachedImage(for: attachment, maxPixel: pixels) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 320, maxHeight: 440)
        } else {
            Image(systemName: "photo").font(.largeTitle).frame(width: 200, height: 200)
        }
    }
}

private struct ImageMenu: ViewModifier {
    let attachment: MessageAttachment
    let images: MediaImageLoader
    let maxSide: CGFloat
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let pixels = (maxSide * displayScale).rounded(.up)
        content
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            .contextMenu {
                ImageMenuItems(attachment: attachment, images: images, previewPixels: pixels)
            } preview: {
                ImageMenuPreview(attachment: attachment, images: images, pixels: pixels)
            }
    }
}

extension View {
    /// The long-press menu of a picture in the transcript (preview, Copy, Save to Photos, Share): the same actions as the
    /// viewer's toolbar. `maxSide` is the size the thumbnail was loaded at (its cached image is the menu's preview).
    func imageMenu(attachment: MessageAttachment, images: MediaImageLoader, maxSide: CGFloat) -> some View {
        modifier(ImageMenu(attachment: attachment, images: images, maxSide: maxSide))
    }
}

/// Shows a transient message on the chat screen (the result of an action chosen in a menu that has no view of its own).
struct ShowToastAction {
    var perform: (ToastMessage) -> Void = { _ in }

    func callAsFunction(_ message: ToastMessage) { perform(message) }
}

extension EnvironmentValues {
    @Entry var showToast = ShowToastAction()
}
