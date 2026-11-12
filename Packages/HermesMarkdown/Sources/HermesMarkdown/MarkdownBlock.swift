import Foundation

/// A block-level Markdown node. Inline content stays Markdown source for `AttributedString(markdown:)`.
public indirect enum MarkdownBlock: Hashable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(text: String)
    case codeBlock(language: String?, code: String)
    case quote([Self])
    case list(MarkdownList)
    case table(MarkdownTable)
    /// A Hermes Desktop transcript directive (`::preview{file="chart.html"}`) of a reply: a block of its own, never text.
    case directive(MarkdownDirective)
    case thematicBreak
}

public struct MarkdownList: Hashable, Sendable {
    public struct Item: Hashable, Sendable {
        /// `nil` for a plain item, `true`/`false` for `- [x]` / `- [ ]`.
        public var checked: Bool?
        public var blocks: [MarkdownBlock]

        public init(checked: Bool?, blocks: [MarkdownBlock]) {
            self.checked = checked
            self.blocks = blocks
        }
    }

    /// Starting number for ordered lists, `nil` for bullets.
    public var start: Int?
    public var items: [Item]
    /// `true` when items are separated by blank lines (or an item holds blank-separated blocks);
    /// renderers use a wider gap between items.
    public var isLoose: Bool

    public init(start: Int?, items: [Item]) {
        self.start = start
        self.items = items
        self.isLoose = false
    }

    public init(start: Int?, items: [Item], isLoose: Bool) {
        self.start = start
        self.items = items
        self.isLoose = isLoose
    }
}

public struct MarkdownTable: Hashable, Sendable {
    public enum Alignment: Hashable, Sendable {
        case leading, center, trailing
    }

    public var alignments: [Alignment]
    public var header: [String]
    public var rows: [[String]]

    public init(alignments: [Alignment], header: [String], rows: [[String]]) {
        self.alignments = alignments
        self.header = header
        self.rows = rows
    }
}
