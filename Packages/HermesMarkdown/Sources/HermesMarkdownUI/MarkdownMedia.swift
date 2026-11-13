import HermesMarkdown
import SwiftUI

/// What the host app supplies to show the files an agent delivers with `MEDIA:/path` tags, and the targets of `::preview`
/// directives: a chip or a picture that can fetch the file from the Hermes host. The package knows the tag, not the host.
public protocol MarkdownMediaProviding: AnyObject {
    @MainActor func mediaView(forPath path: String) -> AnyView
    /// What `::preview{file="…"}` is drawn as: the live page for an HTML file of the host, a link card for an address, a file
    /// card for anything else. `pageHeight`: the page area's height when the target is a page. `isStreaming`: the reply is
    /// still being written (a file it names is read only once it has settled).
    @MainActor func previewView(forFile file: String, pageHeight: CGFloat, isStreaming: Bool) -> AnyView
}

public extension EnvironmentValues {
    /// Without a provider a `MEDIA:` tag is shown as its path.
    @Entry var markdownMedia: (any MarkdownMediaProviding)?
}

/// A paragraph that carries `MEDIA:` tags: its prose and, in place of each tag, the host's file view.
struct MediaParagraphView: View {
    let parts: [MediaTagPart]
    let style: MarkdownStyle

    @Environment(\.markdownMedia) private var provider

    var body: some View {
        VStack(alignment: .leading, spacing: style.tightSpacing + 2) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .text(let text):
                    InlineText(source: text, style: style, font: style.bodyFont, textStyle: style.bodyTextStyle)
                case .media(let path):
                    if let provider {
                        provider.mediaView(forPath: path)
                    } else {
                        Text(path).font(style.codeFont).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A transcript directive of a reply (`::preview{file="chart.html"}`), a block of its own: drawn by the host's provider, never
/// printed as text. One that is still being written is held back while the reply streams (nothing shows), so the raw
/// `::preview{file="…` never flashes and the card, when it comes, is its final size at once.
struct DirectiveBlockView: View {
    let directive: MarkdownDirective
    let style: MarkdownStyle

    @Environment(\.markdownMedia) private var provider
    @Environment(\.markdownIsStreaming) private var isStreaming
    #if canImport(UIKit)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @Environment(\.markdownViewportHeight) private var viewportHeight
    @ScaledMetric(relativeTo: .subheadline) private var headerHeight = CanvasCard.baseHeaderHeight

    /// The page area's height: the directive's, but in a short window (a phone on its side) no more than lets the whole card,
    /// its Open header included, stand between the navigation bar and the composer. Decided from the size class and the
    /// window the transcript reports, both known at the first frame, so nothing moves afterwards; upright it is untouched.
    private func pageHeight(designed: CGFloat) -> CGFloat {
        #if canImport(UIKit)
        guard verticalSizeClass == .compact, let viewport = viewportHeight?() else { return designed }
        return Self.cappedPageHeight(designed: designed, windowHeight: viewport, headerHeight: headerHeight)
        #else
        return designed
        #endif
    }

    /// What a window on its side spends on the navigation bar, the composer, the home indicator and the card's margins.
    static let chromeAllowance: CGFloat = 200

    /// `designed`, or less when the card (this and its header) would not stand whole in a window `windowHeight` tall.
    static func cappedPageHeight(designed: CGFloat, windowHeight: CGFloat, headerHeight: CGFloat) -> CGFloat {
        let fits = (windowHeight - chromeAllowance - headerHeight).rounded(.down)
        return min(designed, max(CGFloat(PreviewDirective.minHeight) / 2, fits))
    }

    var body: some View {
        if directive.isOpen {
            if isStreaming {
                Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
            } else {
                InlineText(source: directive.source, style: style, font: style.bodyFont, textStyle: style.bodyTextStyle).equatable()
            }
        } else if let file = directive.previewFile {
            if let provider {
                provider.previewView(
                    forFile: file,
                    pageHeight: pageHeight(designed: PreviewDirective.inlineHeight(fromAttribute: directive.attributes["height"])),
                    isStreaming: isStreaming
                )
            } else {
                // No host to read the file from: the file's name.
                Text(file).font(style.codeFont).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
