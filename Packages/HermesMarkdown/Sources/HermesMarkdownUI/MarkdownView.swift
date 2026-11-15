import HermesMarkdown
import SwiftUI

/// Renders Markdown (assistant messages, reasoning) as native SwiftUI.
///
/// Cheap to re-render while streaming:
/// - the text is parsed once per distinct string (process-wide cache keyed by the text; a view
///   created with `isStreaming: true` keeps only its latest parse in its own state, so the
///   hundreds of intermediate prefixes of a streamed answer never fill the shared cache),
/// - every block is an `Equatable` view with a stable identity (its index), so appending to the
///   last block never re-lays-out earlier blocks,
/// - no `GeometryReader`s.
public struct MarkdownView: View, Equatable {
    private let markdown: String
    private let style: MarkdownStyle
    private let isStreaming: Bool
    private let selectable: Bool

    @State private var streamingMemo = StreamingParseMemo()

    /// - Parameter isStreaming: pass `true` while the text is still growing; pass `false` (the
    ///   default) for settled text so it is cached across view re-creation (lazy stacks).
    /// - Parameter selectable: in-place text selection. Off where the text lives inside a long-press menu / scroll view
    ///   of its own (the transcript); on by default.
    public init(_ markdown: String, style: MarkdownStyle = .message, isStreaming: Bool = false, selectable: Bool = true) {
        self.markdown = markdown
        self.style = style
        self.isStreaming = isStreaming
        self.selectable = selectable
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.markdown == rhs.markdown && lhs.style == rhs.style
    }

    private var blocks: [MarkdownBlock] {
        guard isStreaming else { return MarkdownParseCache.blocks(for: markdown) }
        return streamingMemo.blocks(for: markdown)
    }

    public var body: some View {
        let content = MarkdownBlocksView(
            blocks: blocks,
            style: style,
            listDepth: 0,
            spacing: style.blockSpacing,
            endsText: true
        )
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

// MARK: - Parse cache

/// Immutable parse result stored in the cache.
final class ParsedMarkdown: Sendable {
    let blocks: [MarkdownBlock]
    init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
}

/// Latest parse of one streaming view. A plain reference held in `@State`: it is a memo, not
/// observed state, so updating it during `body` triggers no re-render.
@MainActor
final class StreamingParseMemo {
    private var text: String?
    private var parsed: [MarkdownBlock] = []

    func blocks(for markdown: String) -> [MarkdownBlock] {
        if text == markdown { return parsed }
        // A settled string may already be cached (e.g. the view switched from streaming to done).
        let result = MarkdownParseCache.cachedBlocks(for: markdown) ?? MarkdownParser.parse(markdown)
        text = markdown
        parsed = result
        MathPrewarm.schedule(markdown: markdown, blocks: result, includeDisplayBlocks: false)
        return result
    }
}

/// Process-wide memo of `MarkdownParser.parse`. Views are re-created freely (lazy stacks, parent
/// state changes); the parse must not be.
enum MarkdownParseCache {
    private static let storage = CacheBox()

    static func cachedBlocks(for markdown: String) -> [MarkdownBlock]? {
        if markdown.isEmpty { return [] }
        return storage.cache.object(forKey: markdown as NSString)?.blocks
    }

    static func blocks(for markdown: String) -> [MarkdownBlock] {
        if let hit = cachedBlocks(for: markdown) { return hit }
        let parsed = ParsedMarkdown(MarkdownParser.parse(markdown))
        storage.cache.setObject(parsed, forKey: markdown as NSString, cost: markdown.utf8.count)
        MathPrewarm.schedule(markdown: markdown, blocks: parsed.blocks, includeDisplayBlocks: true)
        return parsed.blocks
    }

    /// `NSCache` is documented as thread-safe, but is not declared `Sendable` on every platform.
    private final class CacheBox: @unchecked Sendable { // guarded by NSCache's internal locking (the only stored state)
        let cache: NSCache<NSString, ParsedMarkdown> = {
            let cache = NSCache<NSString, ParsedMarkdown>()
            cache.countLimit = 1024
            cache.totalCostLimit = 16 * 1024 * 1024
            return cache
        }()
    }
}

// MARK: - Blocks

struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let style: MarkdownStyle
    let listDepth: Int
    let spacing: CGFloat
    /// The last of `blocks` is the last block of the whole text.
    var endsText = false

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownBlockView(
                    block: blocks[index], style: style, listDepth: listDepth, endsText: endsText && index == blocks.count - 1
                ).equatable()
            }
        }
    }
}

struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    let style: MarkdownStyle
    let listDepth: Int
    /// The block is the last of its text (see `MarkdownBlockRow`).
    var endsText = false

    var body: some View {
        switch block {
        case .heading(let level, let text):
            InlineText(
                source: text, style: style, font: style.headingFont(level: level),
                textStyle: style.headingTextStyle(level: level), endsText: endsText
            )
                .equatable()
                .padding(.top, level <= 2 ? 4 : 2)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            if MediaTags.mightContainTags(text), let parts = MediaTags.parts(in: text) {
                MediaParagraphView(parts: parts, style: style)
            } else if MarkdownImages.mightContainImages(text), let parts = MarkdownImages.parts(in: text) {
                // An image of a file of the host is its picture, like a delivered file.
                MediaParagraphView(parts: parts, style: style)
            } else {
                InlineText(source: text, style: style, font: style.bodyFont, textStyle: style.bodyTextStyle, endsText: endsText).equatable()
            }
        case .codeBlock("math", let code):
            MathBlockView(source: code).equatable()
        case .codeBlock(let language, let code):
            CodeBlockView(code: code, language: language, style: style, isTail: endsText).equatable()
        case .quote(let blocks):
            MarkdownBlocksView(blocks: blocks, style: style, listDepth: listDepth, spacing: style.blockSpacing, endsText: endsText)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 3)
                }
                .foregroundStyle(.secondary)
        case .list(let list):
            MarkdownListView(list: list, style: style, depth: listDepth, endsText: endsText).equatable()
        case .table(let table):
            MarkdownTableView(table: table, style: style).equatable()
        case .directive(let directive):
            DirectiveBlockView(directive: directive, style: style)
        case .thematicBreak:
            Divider().padding(.vertical, 4)
        }
    }
}

// MARK: - Inline text

struct InlineText: View, Equatable {
    let source: String
    let style: MarkdownStyle
    let font: Font
    var textStyle: Font.TextStyle = .body
    var endsText = false

    @Environment(\.markdownFiles) private var files

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.style == rhs.style && lhs.font == rhs.font && lhs.textStyle == rhs.textStyle
            && lhs.endsText == rhs.endsText
    }

    var body: some View {
        InlineContent(
            attributed: InlineRenderer.render(source, codeFont: style.codeFont, files: files), textStyle: textStyle, endsText: endsText
        )
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Lists

struct MarkdownListView: View, Equatable {
    let list: MarkdownList
    let style: MarkdownStyle
    let depth: Int
    var endsText = false

    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 10

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.list == rhs.list && lhs.style == rhs.style && lhs.depth == rhs.depth && lhs.endsText == rhs.endsText
    }

    private var markerWidth: CGFloat {
        guard let start = list.start else { return unit * 1.2 }
        let last = start + max(list.items.count - 1, 0)
        let digits = String(max(last, start)).count
        return unit * CGFloat(digits) + unit * 0.7
    }

    var body: some View {
        let spacing = list.isLoose ? style.blockSpacing : style.tightSpacing
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(list.items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(for: index)
                        .frame(minWidth: markerWidth, alignment: list.start == nil ? .center : .trailing)
                    MarkdownBlocksView(
                        blocks: list.items[index].blocks,
                        style: style,
                        listDepth: depth + 1,
                        spacing: spacing,
                        endsText: endsText && index == list.items.count - 1
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func marker(for index: Int) -> some View {
        let item = list.items[index]
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityLabel(checked ? "Completed" : "Not completed")
        } else if let start = list.start {
            Text("\(start + index).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } else {
            Text(depth == 0 ? "•" : "◦")
                .fontWeight(.bold)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}
