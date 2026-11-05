import Testing
import HermesMarkdown

@Suite("MarkdownParser – pipe tables")
struct ParserTableTests {
    @Test("basic table with header, delimiter and rows")
    func basic() {
        let table = onlyTable(parse("| Name | Qty |\n|------|-----|\n| apple | 3 |\n| pear | 10 |"))
        #expect(table == MarkdownTable(
            alignments: [.leading, .leading],
            header: ["Name", "Qty"],
            rows: [["apple", "3"], ["pear", "10"]]
        ))
    }

    @Test("alignment markers", arguments: [
        ("|:--|", [MarkdownTable.Alignment.leading]),
        ("|--:|", [.trailing]),
        ("|:-:|", [.center]),
        ("|---|", [.leading]),
        ("| :---: | ---: | :--- | --- |", [.center, .trailing, .leading, .leading]),
    ])
    func alignments(_ delimiter: String, _ expected: [MarkdownTable.Alignment]) {
        let header = "|" + Array(repeating: " h ", count: expected.count).joined(separator: "|") + "|"
        let table = onlyTable(parse("\(header)\n\(delimiter)\n"))
        #expect(table?.alignments == expected)
        #expect(table?.header.count == expected.count)
        #expect(table?.rows.isEmpty == true)
    }

    @Test("outer pipes are optional")
    func noOuterPipes() {
        let table = onlyTable(parse("a | b\n--- | ---\n1 | 2"))
        #expect(table?.header == ["a", "b"])
        #expect(table?.rows == [["1", "2"]])
    }

    @Test("escaped pipes stay inside the cell and lose the backslash")
    func escapedPipes() {
        let table = onlyTable(parse("| expr | meaning |\n|---|---|\n| a \\| b | or |\n| `x\\|y` | pipe in code |"))
        #expect(table?.rows == [["a | b", "or"], ["`x|y`", "pipe in code"]])
        // An escaped trailing pipe is content, not the closing pipe.
        let trailing = onlyTable(parse("| a | b |\n|---|---|\n| 1 | 2 \\|"))
        #expect(trailing?.rows == [["1", "2 |"]])
    }

    @Test("ragged rows are padded or truncated to the header width")
    func raggedRows() {
        let table = onlyTable(parse("| a | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 | 3 | 4 | 5 |\n| | | |"))
        #expect(table?.rows == [["1", "", ""], ["1", "2", "3"], ["", "", ""]])
    }

    @Test("inline markdown in cells is preserved for the inline renderer")
    func inlineSource() {
        let table = onlyTable(parse("| **b** | `c` |\n|---|---|\n| [l](http://x.y) | *i* |"))
        #expect(table?.header == ["**b**", "`c`"])
        #expect(table?.rows == [["[l](http://x.y)", "*i*"]])
    }

    // MARK: Streaming prefixes

    @Test("a header line alone stays a paragraph")
    func partialHeader() {
        #expect(parse("| a | b |") == [para("| a | b |")])
        #expect(parse("| a | b") == [para("| a | b")])
        #expect(parse("a | b") == [para("a | b")])
    }

    @Test("a header with an incomplete or mismatched delimiter row stays a paragraph")
    func partialDelimiter() {
        #expect(parse("| a | b |\n|") == [para("| a | b |\n|")])
        #expect(parse("| a | b |\n|---") == [para("| a | b |\n|---")])
        #expect(parse("| a | b |\n|---|") == [para("| a | b |\n|---|")])
        #expect(parse("| a | b |\n|---|---|---|") == [para("| a | b |\n|---|---|---|")])
        #expect(parse("| a | b |\n| : | : |") == [para("| a | b |\n| : | : |")])
        #expect(parse("| a | b |\n|-x-|---|") == [para("| a | b |\n|-x-|---|")])
    }

    @Test("a complete delimiter row turns the paragraph into a table, and rows stream in")
    func streamingRows() {
        let full = "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"
        #expect(onlyTable(parse("| a | b |\n|---|---|"))?.rows.isEmpty == true)
        #expect(onlyTable(parse("| a | b |\n|---|---|\n| 1 | 2 |"))?.rows == [["1", "2"]])
        #expect(onlyTable(parse(full))?.rows == [["1", "2"], ["3", "4"]])
        // A half-typed row is padded, not dropped.
        #expect(onlyTable(parse("| a | b |\n|---|---|\n| 1 | 2 |\n| 3"))?.rows == [["1", "2"], ["3", ""]])
    }

    // MARK: Boundaries

    @Test("text before a table is its own paragraph")
    func tableInterruptsParagraph() {
        let blocks = parse("Here you go:\n| a | b |\n|---|---|\n| 1 | 2 |")
        #expect(blocks.count == 2)
        #expect(blocks[0] == para("Here you go:"))
        #expect(onlyTable([blocks[1]])?.rows == [["1", "2"]])
    }

    @Test("a table ends at a blank line, at a line without pipes, or at another block")
    func tableEnds() {
        let t = "| a | b |\n|---|---|\n| 1 | 2 |"
        #expect(parse(t + "\n\nafter").count == 2)
        #expect(parse(t + "\n\nafter")[1] == para("after"))
        #expect(parse(t + "\nno pipes here")[1] == para("no pipes here"))
        #expect(parse(t + "\n# Heading")[1] == heading(1, "Heading"))
        #expect(parse(t + "\n```\nx\n```")[1] == code("x"))
        let withQuote = parse(t + "\n> quote")
        #expect(withQuote.count == 2)
        #expect(onlyTable([withQuote[0]])?.rows == [["1", "2"]])
        #expect(withQuote[1] == .quote([para("quote")]))
    }

    @Test("two tables separated by a blank line")
    func twoTables() {
        let blocks = parse("| a |\n|---|\n| 1 |\n\n| b |\n|---|\n| 2 |")
        #expect(blocks.count == 2)
        #expect(onlyTable([blocks[0]])?.header == ["a"])
        #expect(onlyTable([blocks[1]])?.header == ["b"])
    }

    @Test("a table inside a block quote")
    func tableInQuote() {
        let blocks = parse("> | a | b |\n> |---|---|\n> | 1 | 2 |")
        guard case .quote(let inner)? = blocks.first else {
            Issue.record("expected quote")
            return
        }
        #expect(onlyTable(inner)?.rows == [["1", "2"]])
    }

    @Test("a lone dashes line is a setext heading, not a table delimiter")
    func dashesAreNotATable() {
        #expect(parse("a | b\n---") == [heading(2, "a | b")])
    }

    @Test("single-column tables need pipes on both lines")
    func singleColumn() {
        #expect(onlyTable(parse("| a |\n|---|\n| 1 |"))?.header == ["a"])
        #expect(parse("a\n---|") == [para("a\n---|")])
    }
}
