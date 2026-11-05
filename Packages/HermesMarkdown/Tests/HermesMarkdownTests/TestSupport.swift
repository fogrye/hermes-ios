import HermesMarkdown

func parse(_ markdown: String) -> [MarkdownBlock] {
    MarkdownParser.parse(markdown)
}

func para(_ text: String) -> MarkdownBlock { .paragraph(text: text) }

func heading(_ level: Int, _ text: String) -> MarkdownBlock { .heading(level: level, text: text) }

func code(_ code: String, _ language: String? = nil) -> MarkdownBlock {
    .codeBlock(language: language, code: code)
}

func bullet(_ items: [MarkdownBlock]..., loose: Bool = false) -> MarkdownBlock {
    .list(MarkdownList(
        start: nil,
        items: items.map { MarkdownList.Item(checked: nil, blocks: $0) },
        isLoose: loose
    ))
}

func ordered(from start: Int, _ items: [MarkdownBlock]..., loose: Bool = false) -> MarkdownBlock {
    .list(MarkdownList(
        start: start,
        items: items.map { MarkdownList.Item(checked: nil, blocks: $0) },
        isLoose: loose
    ))
}

/// Unwraps a single list block.
func onlyList(_ blocks: [MarkdownBlock]) -> MarkdownList? {
    guard blocks.count == 1, case .list(let list) = blocks[0] else { return nil }
    return list
}

/// Unwraps a single table block.
func onlyTable(_ blocks: [MarkdownBlock]) -> MarkdownTable? {
    guard blocks.count == 1, case .table(let table) = blocks[0] else { return nil }
    return table
}
