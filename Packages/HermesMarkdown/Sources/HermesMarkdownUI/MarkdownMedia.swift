import HermesMarkdown
import SwiftUI

/// What the host app supplies to show the files an agent delivers with `MEDIA:/path` tags: a chip or a picture that
/// can fetch the file from the Hermes host. The package knows the tag, not the host.
public protocol MarkdownMediaProviding: AnyObject {
    @MainActor func mediaView(forPath path: String) -> AnyView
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
