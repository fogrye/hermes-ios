import Foundation
import SwiftUI

/// Marks the pieces of a paragraph that are links, so `Text.Layout` can report where they ended up on screen.
private struct LinkTag: TextAttribute {
    let index: Int
}

/// Inline text whose links answer a long press with a link menu (preview, Open, Copy Link, Share Link) the way Safari
/// and Messages do, while a plain press still opens the link and a long press anywhere else falls through to the
/// enclosing view's own menu.
///
/// SwiftUI has no per-link long-press hook on `Text`, so the paragraph is built from one `Text` per attributed run, the
/// link runs tagged with `Text.customAttribute`. The text's layout comes back through `Text.LayoutKey`; a transparent
/// hit area sits exactly over every line of every link and carries the menu and the tap. Paragraphs without links
/// are a bare `Text` and pay nothing.
struct InlineContent: View {
    let attributed: AttributedString

    var body: some View {
        if attributed.runs.contains(where: { $0.link != nil }) {
            LinkedParagraph(attributed: attributed)
        } else {
            Text(attributed)
        }
    }
}

private struct LinkedParagraph: View {
    let attributed: AttributedString

    var body: some View {
        let pieces = LinkedPieces(attributed)
        pieces.text
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                LinkHitAreas(layouts: layouts, urls: pieces.urls)
            }
    }
}

/// Plain, non-Markdown text (a user's own message) whose bare web addresses are links with the same tap and long-press
/// behavior as the links of `MarkdownView`.
public struct LinkedText: View, Equatable {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        InlineContent(attributed: InlineRenderer.linkified(plain: text))
    }
}

/// The paragraph as one concatenated `Text` plus the destination of each tagged link piece.
private struct LinkedPieces {
    let text: Text
    let urls: [URL]

    init(_ attributed: AttributedString) {
        var text = Text(verbatim: "")
        var urls: [URL] = []
        for run in attributed.runs {
            var piece = Text(AttributedString(attributed[run.range]))
            if let url = run.link {
                piece = piece.customAttribute(LinkTag(index: urls.count))
                urls.append(url)
            }
            text = Text("\(text)\(piece)")
        }
        self.text = text
        self.urls = urls
    }
}

/// One transparent, press-sensitive rectangle per laid-out run of every link.
private struct LinkHitAreas: View {
    let layouts: [Text.LayoutKey.AnchoredLayout]
    let urls: [URL]

    @Environment(\.openURL) private var openURL

    private struct Area: Identifiable {
        let id: Int
        let index: Int
        let rect: CGRect
    }

    private func areas(in proxy: GeometryProxy) -> [Area] {
        var areas: [Area] = []
        for anchored in layouts {
            let origin = proxy[anchored.origin]
            for line in anchored.layout {
                for run in line {
                    guard let tag = run[LinkTag.self], urls.indices.contains(tag.index) else { continue }
                    let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                    guard rect.width > 0, rect.height > 0 else { continue }
                    areas.append(Area(id: areas.count, index: tag.index, rect: rect))
                }
            }
        }
        return areas
    }

    var body: some View {
        GeometryReader { proxy in
            ForEach(areas(in: proxy)) { area in
                let url = urls[area.index]
                Color.clear
                    .frame(width: area.rect.width, height: area.rect.height)
                    .contentShape(.rect)
                    .onTapGesture { openURL(url) }
                    .contextMenu {
                        LinkMenuItems(url: url)
                    } preview: {
                        LinkPreview(url: url)
                    }
                    .accessibilityHidden(true)
                    .position(x: area.rect.midX, y: area.rect.midY)
            }
        }
    }
}

/// The actions of a link's long-press menu. Opening goes through the environment's `openURL`, the same path as a tap.
private struct LinkMenuItems: View {
    let url: URL

    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open", systemImage: "safari") { openURL(url) }
        Button(LinkText.isMail(url) ? "Copy Address" : "Copy Link", systemImage: "doc.on.doc") {
            CodeBlockView.copyToPasteboard(LinkText.copyText(for: url))
        }
        ShareLink(item: url) {
            Label("Share Link", systemImage: "square.and.arrow.up")
        }
    }
}

/// What the system lifts above a link's menu: where the link goes (its site, then the full address).
private struct LinkPreview: View {
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(LinkText.title(for: url), systemImage: LinkText.isMail(url) ? "envelope" : "safari")
                .font(.headline)
                .lineLimit(1)
            Text(LinkText.copyText(for: url))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(5)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 300, alignment: .leading)
        .background(.background.secondary)
    }
}

/// Display strings of a link: pure functions of the URL.
enum LinkText {
    static func isMail(_ url: URL) -> Bool { url.scheme?.lowercased() == "mailto" }

    /// The headline of the preview: the host (without a leading `www.`), or the mail address.
    static func title(for url: URL) -> String {
        if isMail(url) { return copyText(for: url) }
        guard var host = url.host(percentEncoded: false), !host.isEmpty else { return url.absoluteString }
        if host.hasPrefix("www."), host.count > 4 { host.removeFirst(4) }
        return host
    }

    /// What "Copy Link" puts on the pasteboard and the preview shows: the address itself for mail links, the URL
    /// otherwise.
    static func copyText(for url: URL) -> String {
        guard isMail(url) else { return url.absoluteString }
        let address = String(url.absoluteString.dropFirst("mailto:".count).prefix { $0 != "?" })
        return address.removingPercentEncoding ?? address
    }
}
