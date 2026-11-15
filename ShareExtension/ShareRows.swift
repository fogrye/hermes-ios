import HermesShare
import SwiftUI
import UniformTypeIdentifiers

/// A shared link as a card: its tile, the title over its host in mono, and the selected text under them. The card keeps its
/// size while the share is read (the lines are always there, redacted until the answer arrives; a long title is cut).
struct LinkRow: View {
    let link: SharedLink?
    let isLoading: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "link")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color(red: 0.067, green: 0.067, blue: 0.075), in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(.subheadline, weight: .semibold))
                    .lineLimit(1)
                Text(host)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(SharePalette.ink3)
                    .lineLimit(1)
                if let selection = link?.selection, !selection.isEmpty {
                    Text("\u{201C}\(selection)\u{201D}")
                        .font(.footnote)
                        .foregroundStyle(SharePalette.ink2)
                        .lineLimit(2)
                        .padding(.top, 4)
                }
            }
            .redacted(reason: link == nil && isLoading ? .placeholder : [])
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(SharePalette.surface, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(SharePalette.hairline, lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        guard let link else { return isLoading ? "Loading the page title" : "This link could not be read" }
        return link.title ?? link.url.absoluteString
    }

    private var host: String {
        guard let link else { return isLoading ? "example.com" : "" }
        return ShareDraft.displayHost(of: link.url)
    }
}

/// A shared piece of text as a card, its first three lines (the card always has room for three).
struct TextRow: View {
    let text: String?
    let isLoading: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "text.quote")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color(red: 0.067, green: 0.067, blue: 0.075), in: .rect(cornerRadius: 10))
            Text(text ?? (isLoading ? "Loading the shared text from the other app" : "This text could not be read"))
                .font(.subheadline)
                .lineLimit(3, reservesSpace: true)
                .redacted(reason: text == nil && isLoading ? .placeholder : [])
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(SharePalette.surface, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(SharePalette.hairline, lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }
}

/// One chip per advertised file. A chip is a spinner while the file is copied, the thumbnail or the file's icon and name
/// afterwards, and a warning with the reason when the file could not be taken; it never changes size.
struct AttachmentChips: View {
    let model: ShareModel

    private enum Chip: Identifiable {
        case loading(Int, String?)
        case ready(ShareAttachment)
        case failed(Int, ShareSkippedItem)

        var id: String {
            switch self {
            case let .loading(index, _): "loading-\(index)"
            case let .ready(attachment): attachment.id
            case let .failed(index, _): "failed-\(index)"
            }
        }
    }

    private var chips: [Chip] {
        guard let content = model.content else {
            return model.attachmentSlots.enumerated().map { .loading($0.offset, $0.element.name) }
        }
        return content.attachments.map(Chip.ready) + content.skipped.enumerated().map { .failed($0.offset, $0.element) }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(chips) { chip in
                    switch chip {
                    case let .loading(_, name): ChipFrame(caption: name ?? " ") { ProgressView() }
                    case let .ready(attachment): ReadyChip(model: model, attachment: attachment)
                    case let .failed(_, item): ChipFrame(caption: Self.reason(item)) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(SharePalette.signal)
                    }
                    }
                }
            }
            // Room for the remove buttons that sit on the chips' corners.
            .padding(.top, 8)
            .padding(.trailing, 16)
        }
    }

    static func reason(_ item: ShareSkippedItem) -> String {
        switch item.reason {
        case .tooLarge: "Over 25 MB"
        case .unreadable: "Unreadable"
        case .unsupported: "Not supported"
        case .overLimit: "Too many"
        }
    }
}

/// The square and the caption every chip shares.
private struct ChipFrame<Content: View>: View {
    static var side: CGFloat { 76 }
    let caption: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 4) {
            content
                .frame(width: Self.side, height: Self.side)
                .background(SharePalette.fill, in: .rect(cornerRadius: 12))
                .clipShape(.rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(SharePalette.hairline, lineWidth: 1) }
            Text(caption)
                .font(.caption2)
                .foregroundStyle(SharePalette.ink3)
                .lineLimit(1)
                .frame(width: Self.side)
        }
    }
}

private struct ReadyChip: View {
    let model: ShareModel
    let attachment: ShareAttachment

    var body: some View {
        ChipFrame(caption: attachment.filename) {
            if let data = model.thumbnail(for: attachment), let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: Self.symbol(for: attachment)).font(.title).foregroundStyle(.secondary)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                withAnimation(.snappy) { model.remove(attachment) }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.55))
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("Remove \(attachment.filename)")
        }
    }

    static func symbol(for attachment: ShareAttachment) -> String {
        guard let identifier = attachment.typeIdentifier, let type = UTType(identifier) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) { return "doc.text" }
        return "doc"
    }
}
