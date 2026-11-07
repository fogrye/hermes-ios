import HermesChat
import QuickLook
import SwiftUI

/// What kind of document an attachment is, from its file name: picks the chip's symbol and label.
nonisolated enum AttachmentFileKind: Equatable {
    case pdf, document, spreadsheet, presentation, archive, text, other

    static func kind(forName name: String) -> Self {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": .pdf
        case "doc", "docx", "odt", "rtf", "pages", "epub": .document
        case "xls", "xlsx", "ods", "csv", "tsv", "numbers": .spreadsheet
        case "ppt", "pptx", "odp", "key": .presentation
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar": .archive
        case "txt", "md", "json", "xml", "yaml", "yml", "log", "html", "htm": .text
        default: .other
        }
    }

    var symbol: String {
        switch self {
        case .pdf: "doc.richtext"
        case .document: "doc.text"
        case .spreadsheet: "tablecells"
        case .presentation: "rectangle.on.rectangle.angled"
        case .archive: "doc.zipper"
        case .text: "doc.plaintext"
        case .other: "doc"
        }
    }

    var label: String {
        switch self {
        case .pdf: "PDF"
        case .document: "Document"
        case .spreadsheet: "Spreadsheet"
        case .presentation: "Presentation"
        case .archive: "Archive"
        case .text: "Text"
        case .other: "File"
        }
    }
}

extension MediaImageLoader {
    /// The attachment as a file in the temporary directory, named like the attachment (Quick Look takes its type from
    /// the extension): from the bytes kept on this device, otherwise fetched from the host (`/api/files/read`).
    func fileURL(for attachment: MessageAttachment) async throws -> URL {
        let data: Data
        if let local = attachment.localPreview {
            data = local
        } else if attachment.path.hasPrefix("local:") {
            throw AttachmentFileError.notSyncedYet
        } else {
            data = try await dashboard.fileData(path: attachment.path)
        }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "AttachmentPreviews", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = attachment.name.isEmpty ? (attachment.path as NSString).lastPathComponent : attachment.name
        let url = directory.appending(path: name.isEmpty ? "file" : name)
        try await Task.detached(priority: .userInitiated) { try data.write(to: url) }.value
        return url
    }
}

enum AttachmentFileError: Error {
    case notSyncedYet
}

/// A file attached to a message (yours or the agent's `MEDIA:` delivery): a chip of fixed size that fetches the file
/// when tapped and shows it full-screen in Quick Look (PDF, Office and iWork documents, text, archives, pictures, …).
struct FileAttachmentChip: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader

    private enum Phase { case idle, loading, failed }

    @State private var phase = Phase.idle

    private var kind: AttachmentFileKind { .kind(forName: attachment.name) }

    var body: some View {
        Button {
            guard phase != .loading else { return }
            phase = .loading
            Task { await open() }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Image(systemName: kind.symbol).opacity(phase == .loading ? 0 : 1)
                    if phase == .loading { ProgressView() }
                }
                .font(.title3)
                .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(attachment.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(phase == .failed ? "Couldn't open — tap to retry" : "\(kind.label) · Tap to preview")
                        .font(.caption)
                        .foregroundStyle(phase == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
                .frame(maxWidth: 220, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.label) attachment \(attachment.name)")
        .accessibilityHint("Previews the file")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat.attachment.file")
    }

    private func open() async {
        do {
            let url = try await images.fileURL(for: attachment)
            phase = .idle
            QuickLookPresenter.present(url)
        } catch {
            phase = .failed
        }
    }
}

/// Presents `QLPreviewController` over whatever is on screen, the way Files and Mail do (its own Done and Share).
@MainActor
enum QuickLookPresenter {
    private final class Source: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }

        func previewControllerDidDismiss(_ controller: QLPreviewController) {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            QuickLookPresenter.active = nil
        }
    }

    private static var active: Source?

    static func present(_ url: URL) {
        guard let top = InAppBrowser.topViewController() else { return }
        let source = Source(url: url)
        active = source
        let controller = QLPreviewController()
        controller.dataSource = source
        controller.delegate = source
        top.present(controller, animated: true)
    }
}
