import Foundation
import HermesMarkdown
import SwiftUI

/// Marks the pieces of a paragraph that react to a press (links, formulas), so `Text.Layout` can report where they
/// ended up on screen.
private struct InlineTag: TextAttribute {
    let index: Int
}

/// Inline text whose links answer a long press with a link menu (preview, Open, Open in Safari, Copy Link, Share Link)
/// the way Safari and Messages do, while a plain press still opens the link and a long press anywhere else falls
/// through to the enclosing view's own menu. Formulas (`$…$`) are laid out as pictures in the line and answer a long
/// press with Copy LaTeX.
///
/// SwiftUI has no per-link long-press hook on `Text`, so the paragraph is built from one `Text` per attributed run, the
/// link and formula runs tagged with `Text.customAttribute`. The text's layout comes back through `Text.LayoutKey`; a
/// transparent hit area sits exactly over every line of every tagged run and carries the menu and the tap. Paragraphs
/// without links or formulas are a bare `Text` and pay nothing.
struct InlineContent: View {
    let attributed: AttributedString
    /// The text style the paragraph is set in: formulas are drawn at its (Dynamic Type scaled) size.
    var textStyle: Font.TextStyle = .body
    /// This paragraph ends the text: it draws the streaming cursor when the environment asks for one.
    var endsText = false

    var body: some View {
        if attributed.runs.contains(where: {
            $0.link != nil || $0[InlineMathAttribute.self] != nil || $0[InlineFileAttribute.self] != nil
        }) {
            InteractiveParagraph(attributed: attributed, textStyle: textStyle, endsText: endsText)
        } else {
            Text(attributed).modifier(StreamingCursorModifier(isActive: endsText))
        }
    }
}

private struct InteractiveParagraph: View {
    let attributed: AttributedString
    let textStyle: Font.TextStyle
    let endsText: Bool

    @ScaledMetric private var fontSize: CGFloat
    /// Bumped when a formula's picture arrives: the paragraph is built again from the renderer's memory.
    @State private var drawn = 0

    init(attributed: AttributedString, textStyle: Font.TextStyle, endsText: Bool) {
        self.attributed = attributed
        self.textStyle = textStyle
        self.endsText = endsText
        _fontSize = ScaledMetric(wrappedValue: textStyle.referencePointSize, relativeTo: textStyle)
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a declaration, not an expression, inside a view builder
        let _ = drawn
        let pieces = InlinePieces(attributed, fontSize: fontSize)
        let pending = pieces.pendingFormulas
        pieces.text
            .modifier(StreamingCursorModifier(isActive: endsText))
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                InlineHitAreas(layouts: layouts, targets: pieces.targets, fontSize: fontSize)
            }
            .task(id: pending.map(\.cacheKey)) {
                for span in pending {
                    await MathRenderer.shared.ensure(span)
                    drawn &+= 1
                }
            }
            .accessibilityLabel(pieces.hasFormulas ? Text(verbatim: String(attributed.characters)) : Text(attributed))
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

/// What a tagged piece of a paragraph stands for.
private enum InlineTarget {
    case link(URL)
    case formula(MathSpan)
    case file(MarkdownFileTarget)
}

/// The paragraph as one concatenated `Text` plus the target of each tagged piece.
private struct InlinePieces {
    let text: Text
    let targets: [InlineTarget]
    /// Formulas without a picture in memory yet.
    let pendingFormulas: [MathSpan]
    let hasFormulas: Bool

    @MainActor
    init(_ attributed: AttributedString, fontSize: CGFloat) {
        var text = Text(verbatim: "")
        var targets: [InlineTarget] = []
        var pending: [MathSpan] = []
        var hasFormulas = false
        let renderer = MathRenderer.shared
        for run in attributed.runs {
            if let span = run[InlineMathAttribute.self] {
                hasFormulas = true
                var piece: Text
                if let metrics = renderer.metrics(for: span) {
                    if let image = renderer.image(for: span, fontSize: fontSize) {
                        piece = Text(image)
                    } else {
                        piece = Text(renderer.blankImage(metrics: metrics, fontSize: fontSize))
                        pending.append(span)
                    }
                    // The picture's bottom edge sits on the baseline; lower it by what hangs under the baseline.
                    let factor = fontSize / MathRenderer.referenceFontSize
                    piece = piece.baselineOffset(-(metrics.height - metrics.baseline) * factor)
                } else {
                    piece = Text(AttributedString(attributed[run.range])).italic()
                    pending.append(span)
                }
                piece = piece.customAttribute(InlineTag(index: targets.count))
                targets.append(.formula(span))
                text = Text("\(text)\(piece)")
                continue
            }
            var piece = Text(AttributedString(attributed[run.range]))
            if let url = run.link {
                piece = piece.customAttribute(InlineTag(index: targets.count))
                targets.append(.link(url))
            } else if let file = run[InlineFileAttribute.self] {
                piece = piece.customAttribute(InlineTag(index: targets.count))
                targets.append(.file(file))
            }
            text = Text("\(text)\(piece)")
        }
        self.text = text
        self.targets = targets
        self.pendingFormulas = pending
        self.hasFormulas = hasFormulas
    }
}

/// One transparent, press-sensitive rectangle per laid-out run of every tagged piece.
private struct InlineHitAreas: View {
    let layouts: [Text.LayoutKey.AnchoredLayout]
    let targets: [InlineTarget]
    let fontSize: CGFloat

    @Environment(\.openURL) private var openURL
    @Environment(\.markdownFiles) private var files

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
                    guard let tag = run[InlineTag.self], targets.indices.contains(tag.index) else { continue }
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
                hitArea(for: targets[area.index], rect: area.rect)
                    .position(x: area.rect.midX, y: area.rect.midY)
            }
        }
    }

    @ViewBuilder
    private func hitArea(for target: InlineTarget, rect: CGRect) -> some View {
        switch target {
        case .link(let url):
            Color.clear
                .frame(width: rect.width, height: rect.height)
                .contentShape(.rect)
                .onTapGesture { openURL(url) }
                .contextMenu {
                    LinkMenuItems(url: url)
                } preview: {
                    LinkPreview(url: url)
                }
                .accessibilityHidden(true)
        case .formula(let span):
            Color.clear
                .frame(width: rect.width, height: rect.height)
                .contentShape(.rect)
                .contextMenu {
                    FormulaMenuItems(span: span)
                } preview: {
                    FormulaPreview(span: span, fontSize: fontSize)
                }
                .accessibilityHidden(true)
        case .file(let target):
            Color.clear
                .frame(width: rect.width, height: rect.height)
                .contentShape(.rect)
                .onTapGesture { files?.open(target) }
                .contextMenu {
                    Button(target.isFolder ? "Open Folder" : "Open File", systemImage: target.isFolder ? "folder" : "doc.text") {
                        files?.open(target)
                    }
                    Button("Copy Path", systemImage: "doc.on.doc") { CodeBlockView.copyToPasteboard(target.path) }
                } preview: {
                    FilePathPreview(target: target)
                }
                .accessibilityHidden(true)
        }
    }
}

/// What the system lifts above a file path's menu: the file's name and its full path.
private struct FilePathPreview: View {
    let target: MarkdownFileTarget

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                target.path.split(separator: "/").last.map(String.init) ?? target.path,
                systemImage: target.isFolder ? "folder" : "doc.text"
            )
                .font(.headline)
                .lineLimit(1)
            Text(target.path)
                .font(.footnote.monospaced())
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

/// The actions of a link's long-press menu. Opening goes through the environment's `openURL`, the same path as a tap.
private struct LinkMenuItems: View {
    let url: URL

    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open", systemImage: "safari") { openURL(url) }
        #if canImport(UIKit)
        if !LinkText.isMail(url) {
            Button("Open in Safari", systemImage: "arrow.up.forward.app") {
                UIApplication.shared.open(url)
            }
        }
        #endif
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

/// The long-press menu of a formula: the TeX source goes to the pasteboard.
private struct FormulaMenuItems: View {
    let span: MathSpan

    var body: some View {
        Button("Copy LaTeX", systemImage: "doc.on.doc") {
            CodeBlockView.copyToPasteboard(span.source)
        }
        Button("Copy as Text", systemImage: "textformat") {
            CodeBlockView.copyToPasteboard(TeXPlainText.convert(span.source))
        }
    }
}

/// The formula at twice the size of the text, lifted above its menu.
private struct FormulaPreview: View {
    let span: MathSpan
    let fontSize: CGFloat

    var body: some View {
        FormulaImage(span: span, fontSize: fontSize * 1.6)
            .padding(16)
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

extension Font.TextStyle {
    /// The size of the style at the default Dynamic Type setting (the base `@ScaledMetric` scales from).
    var referencePointSize: CGFloat {
        switch self {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }
}
