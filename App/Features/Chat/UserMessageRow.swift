import HermesChat
import HermesMarkdownUI
import SwiftUI

/// Right-aligned user bubble with attachments above the text and a delivery footer. The text is selectable in place (a
/// long press); a tap on the bubble opens the row of Copy / Edit & Resend / Share under it.
struct UserMessageRow: View, Equatable {
    let message: UserMessage
    let images: MediaImageLoader
    let onOpenAttachment: (MessageAttachment) -> Void
    let onRetry: () -> Void
    /// The action row under the bubble is open.
    var isExpanded = false
    var onToggleActions: () -> Void = {}
    var canRewind = false
    var onEdit: () -> Void = {}

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.canRewind == rhs.canRewind && lhs.isExpanded == rhs.isExpanded
    }

    /// 20 pt corners, the tail corner (bottom trailing) 6.
    private static let bubbleShape = UnevenRoundedRectangle(
        topLeadingRadius: Theme.Radius.bubble, bottomLeadingRadius: Theme.Radius.bubble, bottomTrailingRadius: 6,
        topTrailingRadius: Theme.Radius.bubble, style: .continuous
    )
    /// The bubble while its actions are open (dark #34343A; light a step darker than the bubble).
    private static var pressedBubble: Color { Color(uiColor: pressedBubbleUI) }
    nonisolated private static var pressedBubbleUI: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x34 / 255, green: 0x34 / 255, blue: 0x3A / 255, alpha: 1)
                : UIColor(red: 0xE2 / 255, green: 0xE2 / 255, blue: 0xDE / 255, alpha: 1)
        }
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
                            AttachmentThumbnail(attachment: attachment, images: images, maxSide: side) {
                                onOpenAttachment(attachment)
                            }
                            .imageMenu(attachment: attachment, images: images, maxSide: side)
                        }
                    }
                }
                ForEach(fileAttachments) { attachment in
                    FileAttachmentChip(attachment: attachment) { onOpenAttachment(attachment) }
                }
                if !message.text.isEmpty {
                    LinkedText(message.text)
                        .textSelection(.enabled)
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(isExpanded ? Self.pressedBubble : Theme.userBubble, in: Self.bubbleShape)
                        .overlay { if isExpanded { Self.bubbleShape.strokeBorder(Theme.ink3, lineWidth: 1.5) } }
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
            .opacity(message.delivery == .sending || message.delivery == .steering ? 0.7 : 1)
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
        case .steering:
            // Accepted, not taken in yet: the same line the applied state takes, so the row keeps its size when it is.
            Label("Steering…", systemImage: "arrow.turn.down.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .transition(.opacity)
                .accessibilityIdentifier("chat.delivery.steering")
        case .steered:
            Label("Steered", systemImage: "arrow.turn.down.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .transition(.opacity)
                .accessibilityIdentifier("chat.delivery.steered")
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
/// the dashboard. The box is laid out once (`MediaImageLoader.box(for:maxSide:)`: the picture's proportions when they are
/// known from the local bytes or an earlier decode, else a `maxSide` square the picture fills) and never changes, so the row
/// does not move when the picture arrives; a cached image is drawn in the very first frame. Until then the box holds a
/// spinner, and when the picture cannot be had it says so and a tap tries again (a tap on a picture that is there opens it).
/// While the viewer a tap asked for is being prepared the picture carries a spinner too.
struct AttachmentThumbnail: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader
    let maxSide: CGFloat
    let onOpen: () -> Void

    @Environment(\.displayScale) private var displayScale
    /// Made by the first run of the task (the decode size needs the display scale); until then a cached image is drawn.
    @State private var load: PictureLoad?
    @State private var attempt = 0

    var body: some View {
        let box = images.box(for: attachment, maxSide: maxSide)
        let phase = load?.phase ?? images.cachedPicture(for: attachment, maxPixel: pixels).map(PictureLoad.Phase.loaded) ?? .loading
        Button {
            if phase.isFailed { attempt += 1 } else { onOpen() }
        } label: {
            ZStack {
                Rectangle().fill(.quaternary)
                switch phase {
                case let .loaded(picture):
                    PictureView(picture: picture, box: box)
                        .transition(.opacity)
                case .loading:
                    ProgressView()
                case .failed:
                    VStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: "arrow.clockwise").font(.title3)
                        Text("Retry").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                }
                OpeningSpinner(path: attachment.path, opening: images.opening)
            }
            .frame(width: box.width, height: box.height)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5)
            }
            .animation(.smooth(duration: 0.2), value: phase.image == nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(for: phase))
        .accessibilityAddTraits(.isButton)
        .task(id: attempt) {
            let model = load ?? makeLoad()
            load = model
            await model.run()
        }
    }

    private var pixels: CGFloat { (maxSide * displayScale).rounded(.up) }

    private func label(for phase: PictureLoad.Phase) -> String {
        if phase.isFailed { return "Couldn't load \(attachment.name). Retry" }
        return "\(phase.picture?.isAnimated == true ? "Animated image" : "Image") attachment \(attachment.name)"
    }

    private func makeLoad() -> PictureLoad {
        let (images, attachment, pixels) = (images, attachment, pixels)
        return PictureLoad(cached: images.cachedPicture(for: attachment, maxPixel: pixels)) {
            try await images.loadPicture(for: attachment, maxPixel: pixels)
        }
    }

    /// The box of a picture with the proportions of `aspect`: it fits into `maxSide` × `maxSide` on its long edge.
    /// Degenerate input gives a square.
    nonisolated static func boxSize(aspect: CGSize, maxSide: CGFloat) -> CGSize {
        guard aspect.width > 0, aspect.height > 0 else { return CGSize(width: maxSide, height: maxSide) }
        let factor = maxSide / max(aspect.width, aspect.height)
        return CGSize(width: max(1, aspect.width * factor), height: max(1, aspect.height * factor))
    }
}

/// The spinner over the picture whose viewer is being prepared. Its own view, so that only it reads the observed state.
private struct OpeningSpinner: View {
    let path: String
    let opening: FileOpeningState

    var body: some View {
        if opening.path == path {
            ZStack {
                Color.black.opacity(0.28)
                ProgressView().tint(.white)
            }
            .transition(.opacity)
            .accessibilityLabel("Opening")
        }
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
