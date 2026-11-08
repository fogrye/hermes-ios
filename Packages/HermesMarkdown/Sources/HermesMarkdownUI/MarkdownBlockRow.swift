import HermesMarkdown
import SwiftUI

/// One top-level block of a Markdown text (a paragraph, a heading, a code block, a table, a list, a quote) as a view of
/// its own, so that a long text can be laid out by a lazy stack block by block: a reply of 100 blocks is then 100 small
/// rows the stack measures as it scrolls to them, instead of one row thousands of points tall (whose estimated height
/// swings with every measurement and, with its neighbours' sizes, kept the stack from settling).
///
/// Looks exactly like the same block inside `MarkdownView`: same font, color, selection and width.
public struct MarkdownBlockRow: View, Equatable {
    private let block: MarkdownBlock
    private let style: MarkdownStyle
    private let selectable: Bool
    private let isStreaming: Bool
    private let endsText: Bool

    /// - Parameter selectable: in-place text selection (off while the text is still streaming).
    /// - Parameter isStreaming: the text is still receiving deltas, so rich renderers (formulas, previews) wait for the
    ///   block to settle; defaults to `!selectable`, which is what the transcript passes while a reply streams.
    /// - Parameter endsText: this is the last block of its text. While the text streams, its code fence may be open, and
    ///   an html or svg block shows a stand-in until the text settles.
    public init(
        block: MarkdownBlock,
        style: MarkdownStyle = .message,
        selectable: Bool = true,
        isStreaming: Bool? = nil,
        endsText: Bool = false
    ) {
        self.block = block
        self.style = style
        self.selectable = selectable
        self.isStreaming = isStreaming ?? !selectable
        self.endsText = endsText
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.style == rhs.style && lhs.selectable == rhs.selectable
            && lhs.isStreaming == rhs.isStreaming && lhs.endsText == rhs.endsText
    }

    public var body: some View {
        let content = MarkdownBlockView(block: block, style: style, listDepth: 0, endsText: endsText)
            .equatable()
            .font(style.bodyFont)
            .foregroundStyle(style.foreground)
            .environment(\.markdownIsStreaming, isStreaming)
        Group {
            if selectable {
                content.textSelection(.enabled)
            } else {
                content.textSelection(.disabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension MarkdownStyle {
    /// The space between two blocks of a text in this style.
    public var spacingBetweenBlocks: CGFloat { blockSpacing }
}

/// The parsed blocks of a text: settled text is memoized process-wide (see `MarkdownView`), so a view and the code that
/// plans its rows never parse the same string twice.
public enum MarkdownBlocks {
    /// The blocks of `markdown`, from the shared cache (parsed and stored on a miss). Safe to call from any thread.
    nonisolated public static func cached(_ markdown: String) -> [MarkdownBlock] {
        MarkdownParseCache.blocks(for: markdown)
    }
}
