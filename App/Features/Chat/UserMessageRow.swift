import HermesChat
import HermesMarkdownUI
import SwiftUI

/// Right-aligned user bubble with attachments above the text and a delivery footer. The text is selectable in place (a
/// long press); a tap on the bubble opens the row of Copy / Edit & Resend / Share under it.
struct UserMessageRow: View, Equatable {
    let message: UserMessage
    let images: MediaImageLoader
    let onOpenImage: (MessageAttachment) -> Void
    let onRetry: () -> Void
    /// The action row under the bubble is open.
    var isExpanded = false
    var onToggleActions: () -> Void = {}
    var canRewind = false
    var onEdit: () -> Void = {}

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.canRewind == rhs.canRewind && lhs.isExpanded == rhs.isExpanded
    }

    private var imageAttachments: [MessageAttachment] { message.attachments.filter { $0.kind == .image } }
    private var fileAttachments: [MessageAttachment] { message.attachments.filter { $0.kind == .file } }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 56)
            VStack(alignment: .trailing, spacing: Theme.Spacing.xs + 2) {
                if !imageAttachments.isEmpty {
                    let side: CGFloat = imageAttachments.count == 1 ? 220 : 130
                    FlowLayout(spacing: Theme.Spacing.xs + 2, alignment: .trailing) {
                        ForEach(imageAttachments) { attachment in
                            Button { onOpenImage(attachment) } label: {
                                AttachmentThumbnail(attachment: attachment, images: images, maxSide: side)
                            }
                            .buttonStyle(.plain)
                            .imageMenu(attachment: attachment, images: images, maxSide: side)
                            .accessibilityLabel("Image attachment \(attachment.name)")
                            .accessibilityAddTraits(.isButton)
                        }
                    }
                }
                ForEach(fileAttachments) { attachment in
                    FileChip(name: attachment.name)
                }
                if !message.text.isEmpty {
                    LinkedText(message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
                        .contentShape(.rect)
                        .onTapGesture(perform: onToggleActions)
                        .accessibilityAction(named: isExpanded ? "Hide message actions" : "Show message actions", onToggleActions)
                    if isExpanded {
                        UserMessageActionsRow(text: message.text, canEdit: canRewind && !message.isUnsent, onEdit: onEdit)
                            .disclosureTransition()
                    }
                }
                footer
            }
            .opacity(message.delivery == .sending ? 0.7 : 1)
            .animation(.smooth(duration: 0.2), value: message.delivery)
            .animation(.smooth(duration: 0.25), value: isExpanded)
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
                .accessibilityIdentifier("chat.delivery.queued")
        case .steered:
            Label("Steered", systemImage: "arrow.turn.down.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .transition(.opacity)
                .accessibilityIdentifier("chat.delivery.steered")
        case .redirected:
            Label("Redirected", systemImage: "arrow.uturn.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .transition(.opacity)
                .accessibilityIdentifier("chat.delivery.redirected")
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

/// An attachment image inside a box of fixed size: the local preview first, otherwise loaded from the host through
/// the dashboard. The box is reserved before anything loads (the picture's proportions when they are known from the
/// local bytes or an earlier decode, else a `maxSide` square), so the row never changes height when the image arrives;
/// a cached image is drawn in the very first frame.
struct AttachmentThumbnail: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader
    let maxSide: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: UIImage?
    @State private var failed = false

    var body: some View {
        let image = loaded ?? images.cachedImage(for: attachment, maxPixel: pixels)
        let box = images.knownSize(of: attachment).map { Self.boxSize(aspect: $0, maxSide: maxSide) }
            ?? CGSize(width: maxSide, height: maxSide)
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
        .frame(width: box.width, height: box.height)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .animation(.smooth(duration: 0.2), value: image == nil)
        .task(id: attachment.path) {
            guard images.cachedImage(for: attachment, maxPixel: pixels) == nil else { return }
            loaded = await images.image(for: attachment, maxPixel: pixels)
            failed = loaded == nil
        }
    }

    private var pixels: CGFloat { (maxSide * displayScale).rounded(.up) }

    /// The box of a picture with the proportions of `aspect`: it fits into `maxSide` × `maxSide` on its long edge.
    /// Degenerate input gives a square.
    nonisolated static func boxSize(aspect: CGSize, maxSide: CGFloat) -> CGSize {
        guard aspect.width > 0, aspect.height > 0 else { return CGSize(width: maxSide, height: maxSide) }
        let factor = maxSide / max(aspect.width, aspect.height)
        return CGSize(width: max(1, aspect.width * factor), height: max(1, aspect.height * factor))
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
