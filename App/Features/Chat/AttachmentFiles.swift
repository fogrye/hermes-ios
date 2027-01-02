import HermesChat
import SwiftUI

/// What kind of document an attachment is, from its file name: picks the chip's symbol and label.
nonisolated enum AttachmentFileKind: Equatable {
    case pdf, document, spreadsheet, presentation, archive, text, contact, other

    static func kind(forName name: String) -> Self {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": .pdf
        case "doc", "docx", "odt", "rtf", "pages", "epub": .document
        case "xls", "xlsx", "ods", "csv", "tsv", "numbers": .spreadsheet
        case "ppt", "pptx", "odp", "key": .presentation
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar": .archive
        case "txt", "md", "json", "xml", "yaml", "yml", "log", "html", "htm": .text
        case "vcf", "vcard": .contact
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
        case .contact: "person.crop.circle"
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
        case .contact: "Contact"
        case .other: "File"
        }
    }
}

/// A file attached to a message (yours or the agent's `MEDIA:` delivery): a chip of fixed size. A tap opens the file in the
/// file viewer, the page every file of the chat opens (`ChatFileLinker.openAttachment`).
struct FileAttachmentChip: View {
    let attachment: MessageAttachment
    let open: () -> Void

    private var kind: AttachmentFileKind { .kind(forName: attachment.name) }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: kind.symbol)
                    .font(.title3)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(attachment.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .fadeMiddleTruncation()
                    Text("\(kind.label) · Tap to preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
}
