import Testing
import HermesMarkdown

@Suite("MarkdownParser – leaf and container blocks")
struct ParserBlockTests {
    // MARK: Empty / whitespace

    @Test("empty and blank input produce no blocks", arguments: ["", "\n", "   \n\t\n  ", "\r\n\r\n"])
    func emptyInput(_ input: String) {
        #expect(parse(input).isEmpty)
    }

    // MARK: Headings

    @Test("ATX headings", arguments: [
        ("# One", heading(1, "One")),
        ("## Two", heading(2, "Two")),
        ("### Three", heading(3, "Three")),
        ("#### Four", heading(4, "Four")),
        ("##### Five", heading(5, "Five")),
        ("###### Six", heading(6, "Six")),
        ("  ## Indented up to three spaces", heading(2, "Indented up to three spaces")),
        ("## Closing hashes ##", heading(2, "Closing hashes")),
        ("## Not closing#", heading(2, "Not closing#")),
        ("# **bold** `code`", heading(1, "**bold** `code`")),
        ("#\ttab separated", heading(1, "tab separated")),
        ("#", heading(1, "")),
        ("###   ", heading(3, "")),
    ])
    func atxHeadings(_ input: String, _ expected: MarkdownBlock) {
        #expect(parse(input) == [expected])
    }

    @Test("lines that merely look like headings stay paragraphs", arguments: [
        "####### seven hashes",
        "#hashtag",
        "    # four spaces is code, handled elsewhere",
    ])
    func notHeadings(_ input: String) {
        let blocks = parse(input)
        #expect(blocks.count == 1)
        if case .heading = blocks[0] { Issue.record("parsed as heading: \(input)") }
    }

    @Test("setext headings turn the preceding paragraph into a heading")
    func setext() {
        #expect(parse("Title\n=====") == [heading(1, "Title")])
        #expect(parse("Title\n-----") == [heading(2, "Title")])
        #expect(parse("Title\n=") == [heading(1, "Title")])
        #expect(parse("Multi\nline\n---") == [heading(2, "Multi line")])
        #expect(parse("Title\n---  ") == [heading(2, "Title")])
        #expect(parse("Title\n===\nbody") == [heading(1, "Title"), para("body")])
    }

    @Test("setext underline versus thematic break")
    func setextVersusThematicBreak() {
        // After a blank line `---` cannot underline anything.
        #expect(parse("text\n\n---") == [para("text"), .thematicBreak])
        // Spaced dashes are a thematic break even right after a paragraph.
        #expect(parse("text\n- - -") == [para("text"), .thematicBreak])
        // `===` alone is just text.
        #expect(parse("===") == [para("===")])
        // A thematic break at the very start.
        #expect(parse("---\ntext") == [.thematicBreak, para("text")])
    }

    // MARK: Thematic breaks

    @Test("thematic breaks", arguments: ["---", "***", "___", "- - -", "* * *", "_ _ _", "-----", "  ***", " ----   "])
    func thematicBreaks(_ input: String) {
        #expect(parse(input) == [.thematicBreak])
    }

    @Test("not thematic breaks", arguments: ["--", "**", "-*-", "--- a"])
    func notThematicBreaks(_ input: String) {
        #expect(!parse(input).contains(.thematicBreak))
    }

    // MARK: Paragraphs

    @Test("paragraphs keep soft breaks as newlines and trim line edges")
    func paragraphs() {
        #expect(parse("one\ntwo") == [para("one\ntwo")])
        #expect(parse("one  \n   two   ") == [para("one\ntwo")])
        #expect(parse("one\n\ntwo") == [para("one"), para("two")])
        #expect(parse("one\n\n\n\n  \ntwo") == [para("one"), para("two")])
        #expect(parse("**bold** and *it* `code` [l](http://x.y)") == [para("**bold** and *it* `code` [l](http://x.y)")])
    }

    @Test("HTML-ish lines are plain paragraph text")
    func htmlLines() {
        #expect(parse("<div>hi</div>") == [para("<div>hi</div>")])
        #expect(parse("<br/>\ntext") == [para("<br/>\ntext")])
        #expect(parse("<details>\n<summary>S</summary>\n\nbody\n\n</details>")
            == [para("<details>\n<summary>S</summary>"), para("body"), para("</details>")])
        #expect(parse("<!-- comment -->") == [para("<!-- comment -->")])
    }

    // MARK: Fenced code

    @Test("fenced code with info strings")
    func fencedCode() {
        #expect(parse("```swift\nlet x = 1\n```") == [code("let x = 1", "swift")])
        #expect(parse("~~~python\nprint(1)\n~~~") == [code("print(1)", "python")])
        #expect(parse("```\nplain\n```") == [code("plain", nil)])
        #expect(parse("```python title=\"a.py\" {1,2}\nx\n```") == [code("x", "python")])
        #expect(parse("```  js  \nx\n```") == [code("x", "js")])
        #expect(parse("```c++\nint a;\n```") == [code("int a;", "c++")])
    }

    @Test("fence delimiters: lengths, mixed characters, indentation")
    func fenceDelimiters() {
        // A closing fence must be at least as long as the opening one.
        #expect(parse("````\n```\ninner\n```\n````") == [code("```\ninner\n```")])
        // A different fence character does not close.
        #expect(parse("```\n~~~\n```") == [code("~~~")])
        // Closing fence may be longer.
        #expect(parse("```\nx\n`````") == [code("x")])
        // Closing fence cannot carry an info string.
        #expect(parse("```\n```js\n```") == [code("```js")])
        // Opening indentation is stripped from content lines (up to its width).
        #expect(parse("  ```\n  a\n    b\n c\n  ```") == [code("a\n  b\nc")])
        // Blank lines are preserved.
        #expect(parse("```\na\n\n\nb\n```") == [code("a\n\n\nb")])
        // Content after the closing fence is a new block.
        #expect(parse("```\nx\n```\nafter") == [code("x"), para("after")])
    }

    @Test("a fence interrupts a paragraph and backtick fences cannot contain backticks in the info")
    func fenceInterrupts() {
        #expect(parse("text\n```\ncode\n```") == [para("text"), code("code")])
        #expect(parse("```inline``` text") == [para("```inline``` text")])
    }

    @Test("unterminated fences become code to the end of the input (streaming)")
    func unterminatedFence() {
        #expect(parse("```swift\nlet a = 1\nlet b") == [code("let a = 1\nlet b", "swift")])
        #expect(parse("```") == [code("")])
        #expect(parse("```py") == [code("", "py")])
        #expect(parse("intro\n\n```\npartial") == [para("intro"), code("partial")])
        // A half-typed closing fence is just a content line.
        #expect(parse("```\nx\n``") == [code("x\n``")])
        // Trailing newline after the last content line does not add a phantom line.
        #expect(parse("```\nx\n") == [code("x")])
    }

    // MARK: Indented code

    @Test("indented code blocks")
    func indentedCode() {
        #expect(parse("    let x = 1") == [code("let x = 1")])
        #expect(parse("\tlet x = 1") == [code("let x = 1")])
        #expect(parse("    a\n\n    b") == [code("a\n\nb")])
        #expect(parse("    a\n      b") == [code("a\n  b")])
        #expect(parse("    a\n\n\nafter") == [code("a"), para("after")])
        #expect(parse("para\n\n    code\n\npara2") == [para("para"), code("code"), para("para2")])
    }

    @Test("indentation cannot interrupt a paragraph")
    func indentedLineContinuesParagraph() {
        #expect(parse("text\n    more") == [para("text\nmore")])
    }

    // MARK: Math

    @Test("$$ math blocks become code blocks with the math language")
    func math() {
        #expect(parse("$$\nE = mc^2\n$$") == [code("E = mc^2", "math")])
        #expect(parse("$$ E = mc^2 $$") == [code("E = mc^2", "math")])
        #expect(parse("$$\na\nb\n$$\nafter") == [code("a\nb", "math"), para("after")])
        #expect(parse("$$\nx = 1 $$") == [code("x = 1", "math")])
        // Unterminated while streaming.
        #expect(parse("$$\nx = 1\ny") == [code("x = 1\ny", "math")])
        #expect(parse("$$") == [code("", "math")])
    }

    @Test("a $$ in prose is not math")
    func dollarsInProse() {
        #expect(parse("$$5 and more") == [para("$$5 and more")])
        #expect(parse("costs $5") == [para("costs $5")])
    }

    // MARK: Quotes

    @Test("block quotes")
    func quotes() {
        #expect(parse("> quote") == [.quote([para("quote")])])
        #expect(parse(">quote") == [.quote([para("quote")])])
        #expect(parse("> a\n> b") == [.quote([para("a\nb")])])
        #expect(parse("> a\n>\n> b") == [.quote([para("a"), para("b")])])
        #expect(parse("> a\n\n> b") == [.quote([para("a")]), .quote([para("b")])])
        #expect(parse("> a\nafter lazy") == [.quote([para("a\nafter lazy")])])
        #expect(parse("> a\n\nafter") == [.quote([para("a")]), para("after")])
        #expect(parse(">") == [.quote([])])
    }

    @Test("nested block quotes and quotes holding other blocks")
    func nestedQuotes() {
        #expect(parse("> > inner") == [.quote([.quote([para("inner")])])])
        #expect(parse("> outer\n> > inner\n> back") == [.quote([para("outer"), .quote([para("inner\nback")])])])
        #expect(parse("> # Title\n> text") == [.quote([heading(1, "Title"), para("text")])])
        #expect(parse("> - a\n> - b") == [.quote([bullet([para("a")], [para("b")])])])
        #expect(parse("> ```js\n> x()\n> ```") == [.quote([code("x()", "js")])])
        #expect(parse("> ```js\n> x()\nlazy") == [.quote([code("x()", "js")]), para("lazy")])
    }

    @Test("a block start after a quote is not a lazy continuation")
    func quoteInterrupted() {
        #expect(parse("> a\n# H") == [.quote([para("a")]), heading(1, "H")])
        #expect(parse("> a\n---") == [.quote([para("a")]), .thematicBreak])
        #expect(parse("> a\n- item") == [.quote([para("a")]), bullet([para("item")])])
    }

    // MARK: Line endings and whitespace

    @Test("CRLF and CR input parses like LF")
    func lineEndings() {
        let lf = "# T\n\ntext one\ntext two\n\n- a\n- b\n\n```swift\nlet x\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"
        let expected = parse(lf)
        #expect(expected.count == 5)
        #expect(parse(lf.replacingOccurrences(of: "\n", with: "\r\n")) == expected)
        #expect(parse(lf.replacingOccurrences(of: "\n", with: "\r")) == expected)
    }

    @Test("trailing newlines and surrounding blank lines are ignored")
    func trailingNewlines() {
        #expect(parse("text\n\n\n") == [para("text")])
        #expect(parse("\n\n\ntext") == [para("text")])
    }

    @Test("non-ASCII text survives byte-level slicing")
    func unicode() {
        #expect(parse("# Привет мир 🌍") == [heading(1, "Привет мир 🌍")])
        #expect(parse("日本語\nテキスト") == [para("日本語\nテキスト")])
        #expect(parse("```\n🙂 émoji\n```") == [code("🙂 émoji")])
        #expect(parse("- ünï\n- 😀") == [bullet([para("ünï")], [para("😀")])])
    }

    // MARK: Mixed document

    @Test("a realistic assistant message")
    func document() {
        let md = """
        Here is a plan:

        1. Install **deps**
        2. Run:

           ```bash
           npm test
           ```

        > Note: tests are slow.

        | Step | Time |
        |:-----|-----:|
        | build | 3s |

        Done.
        """
        let blocks = parse(md)
        #expect(blocks.count == 5)
        #expect(blocks[0] == para("Here is a plan:"))
        guard case .list(let list) = blocks[1] else {
            Issue.record("expected list, got \(blocks[1])")
            return
        }
        #expect(list.start == 1)
        #expect(list.items.count == 2)
        #expect(list.items[1].blocks == [para("Run:"), code("npm test", "bash")])
        #expect(list.isLoose)
        #expect(blocks[2] == .quote([para("Note: tests are slow.")]))
        #expect(onlyTable([blocks[3]])?.alignments == [.leading, .trailing])
        #expect(blocks[4] == para("Done."))
    }
}
