import HermesChat
import SwiftUI

/// Right-aligned user bubble with attachments above the text and a delivery footer.
struct UserMessageRow: View, Equatable {
    let message: UserMessage
    let images: MediaImageLoader
    let onOpenImage: (MessageAttachment) -> Void
    let onRetry: () -> Void

    nonisolated static func == (lhs: UserMessageRow, rhs: UserMessageRow) -> Bool {
        lhs.message == rhs.message
    }

    private var imageAttachments: [MessageAttachment] { message.attachments.filter { $0.kind == .image } }
    private var fileAttachments: [MessageAttachment] { message.attachments.filter { $0.kind == .file } }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 56)
            VStack(alignment: .trailing, spacing: Theme.Spacing.xs + 2) {
                if !imageAttachments.isEmpty {
                    FlowLayout(spacing: Theme.Spacing.xs + 2, alignment: .trailing) {
                        ForEach(imageAttachments) { attachment in
                            Button { onOpenImage(attachment) } label: {
                                AttachmentThumbnail(attachment: attachment, images: images, size: imageAttachments.count == 1 ? 180 : 112)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Image attachment \(attachment.name)")
                            .accessibilityAddTraits(.isButton)
                        }
                    }
                }
                ForEach(fileAttachments) { attachment in
                    FileChip(name: attachment.name)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
                }
                footer
            }
            .opacity(message.delivery == .sending ? 0.7 : 1)
            .animation(.smooth(duration: 0.2), value: message.delivery)
        }
        .contextMenu {
            if !message.text.isEmpty {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.message.user")
    }

    @ViewBuilder
    private var footer: some View {
        switch message.delivery {
        case .queued:
            Label("Queued", systemImage: "clock")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .transition(.opacity)
        case .failed:
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: "exclamationmark.circle.fill")
                Text("Not delivered")
                Button("Retry", action: onRetry)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("chat.retry")
            }
            .font(.caption)
            .foregroundStyle(.red)
            .transition(.opacity)
        case .sending, .sent:
            EmptyView()
        }
    }
}

/// An attachment image: the local preview first, otherwise loaded from the host through the dashboard.
struct AttachmentThumbnail: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader
    let size: CGFloat

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else if failed {
                Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
        .animation(.smooth(duration: 0.2), value: image == nil)
        .task(id: attachment.path) {
            let pixels = size * 3
            if let cached = images.cachedImage(for: attachment, maxPixel: pixels) {
                image = cached
                return
            }
            image = await images.image(for: attachment, maxPixel: pixels)
            failed = image == nil
        }
    }
}

struct FileChip: View {
    let name: String

    var body: some View {
        Label(name, systemImage: "doc")
            .font(.subheadline)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary, in: Capsule())
            .accessibilityLabel("File attachment \(name)")
    }
}

/// Wraps children onto rows, aligned to one edge.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(in: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(in: bounds.width, subviews: subviews) {
            var x: CGFloat = alignment == .trailing ? bounds.maxX - row.width : bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(in maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + needed > maxWidth, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            let isFirst = rows[rows.count - 1].indices.isEmpty
            rows[rows.count - 1].width += isFirst ? size.width : size.width + spacing
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
            rows[rows.count - 1].indices.append(index)
        }
        return rows
    }
}
