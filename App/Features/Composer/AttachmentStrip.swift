import HermesCore
import SwiftUI

/// Horizontal strip of pending attachments above the text field, each removable.
struct AttachmentStrip: View {
    let attachments: [PendingAttachment]
    let loadingCount: Int
    let onRemove: (PendingAttachment.ID) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(attachments) { attachment in
                    AttachmentChip(attachment: attachment) { onRemove(attachment.id) }
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
                ForEach(0..<loadingCount, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: 56, height: 56)
                        .overlay { ProgressView() }
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                        .accessibilityLabel("Loading attachment")
                }
            }
            .padding(.horizontal, Theme.Spacing.xs)
            .padding(.top, Theme.Spacing.s)
            .padding(.trailing, Theme.Spacing.s)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("composer.attachments")
    }
}

private struct AttachmentChip: View {
    let attachment: PendingAttachment
    let onRemove: () -> Void

    var body: some View {
        Group {
            switch attachment.kind {
            case .image:
                DataImage(id: attachment.id, data: attachment.thumbnail ?? attachment.data)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            case .file:
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "doc.fill").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(attachment.filename).font(.footnote.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Text(ChatFormat.fileSize(attachment.data.count)).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 140, alignment: .leading)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(height: 56)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            }
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.65))
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 14, y: -14)
            .accessibilityLabel("Remove \(attachment.filename)")
            .accessibilityIdentifier("composer.attachment.remove")
        }
        .padding(.trailing, 6)
    }
}

/// An image decoded once from `data` (small JPEG thumbnails), not on every body pass.
struct DataImage: View {
    let id: AnyHashable
    let data: Data?

    @State private var image: UIImage?

    init(id: some Hashable, data: Data?) {
        self.id = AnyHashable(id)
        self.data = data
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: id) {
            guard let data else { return }
            image = await Self.decode(data)
        }
    }

    nonisolated private static func decode(_ data: Data) async -> UIImage? {
        await UIImage(data: data)?.byPreparingForDisplay()
    }
}
