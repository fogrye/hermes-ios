import Testing
import HermesMarkdown

@Suite("MarkdownParser – lists")
struct ParserListTests {
    @Test("bullet markers")
    func bulletMarkers() {
        for marker in ["-", "*", "+"] {
            let list = onlyList(parse("\(marker) a\n\(marker) b"))
            #expect(list?.start == nil)
            #expect(list?.items.map(\.blocks) == [[para("a")], [para("b")]])
        }
    }

    @Test("changing the bullet character starts a new list")
    func bulletChange() {
        #expect(parse("- a\n* b") == [bullet([para("a")]), bullet([para("b")])])
    }

    @Test("ordered lists keep their start number and delimiter kind")
    func orderedStart() {
        #expect(onlyList(parse("1. a\n2. b"))?.start == 1)
        #expect(onlyList(parse("3. a\n4. b\n5. c"))?.start == 3)
        #expect(onlyList(parse("0. a"))?.start == 0)
        #expect(onlyList(parse("10) a\n11) b"))?.start == 10)
        // Numbers after the first are ignored; the renderer counts from `start`.
        #expect(onlyList(parse("1. a\n1. b\n1. c"))?.items.count == 3)
        // `.` and `)` are different list kinds.
        #expect(parse("1. a\n2) b") == [ordered(from: 1, [para("a")]), ordered(from: 2, [para("b")])])
        // More than nine digits is not a list marker.
        #expect(parse("1234567890. a") == [para("1234567890. a")])
    }

    @Test("a bullet list followed by an ordered list is two lists")
    func kindChange() {
        #expect(parse("- a\n1. b") == [bullet([para("a")]), ordered(from: 1, [para("b")])])
    }

    @Test("what may interrupt a paragraph")
    func interruptingParagraph() {
        #expect(parse("text\n- a") == [para("text"), bullet([para("a")])])
        #expect(parse("text\n1. a") == [para("text"), ordered(from: 1, [para("a")])])
        // CommonMark: an ordered item not numbered 1 does not interrupt a paragraph.
        #expect(parse("text\n2. a") == [para("text\n2. a")])
        // Neither does an empty item.
        #expect(parse("text\n-") == [heading(2, "text")])
        #expect(parse("text\n*") == [para("text\n*")])
    }

    @Test("markers without following space are text")
    func notMarkers() {
        #expect(parse("-a") == [para("-a")])
        #expect(parse("**bold**") == [para("**bold**")])
        #expect(parse("1.5 is a number") == [para("1.5 is a number")])
        #expect(parse("* * *") == [.thematicBreak])
    }

    @Test("nested lists by indentation")
    func nested() {
        let two = parse("- a\n  - b\n  - c\n- d")
        #expect(two == [bullet(
            [para("a"), bullet([para("b")], [para("c")])],
            [para("d")]
        )])

        // Content column of `1. ` is 3.
        let three = parse("1. a\n   - b\n2. c")
        #expect(three == [
            ordered(
                from: 1,
                [para("a"), bullet([para("b")])],
                [para("c")]
            ),
        ])

        let deep = parse("- a\n  - b\n    - c")
        #expect(deep == [bullet([para("a"), bullet([para("b"), bullet([para("c")])])])])

        // Ordered inside bullet inside ordered.
        let mixed = parse("1. a\n   - b\n     1. c")
        #expect(mixed == [ordered(from: 1, [para("a"), bullet([para("b"), ordered(from: 1, [para("c")])])])])
    }

    @Test("a sibling indented by 1 to 3 spaces is still a sibling")
    func siblingIndent() {
        #expect(parse("- a\n - b\n  - c") == [bullet([para("a")], [para("b")], [para("c")])])
    }

    @Test("tight lists versus loose lists")
    func looseness() {
        #expect(onlyList(parse("- a\n- b\n- c"))?.isLoose == false)
        #expect(onlyList(parse("- a\n\n- b"))?.isLoose == true)
        #expect(onlyList(parse("1. a\n\n2. b\n3. c"))?.isLoose == true)
        // Two blocks in one item separated by a blank line make the list loose.
        #expect(onlyList(parse("- a\n\n  b\n- c"))?.isLoose == true)
        // A blank line deep inside a nested list does not make the outer list loose.
        let outer = onlyList(parse("- a\n  - x\n\n  - y\n- b"))
        #expect(outer?.isLoose == false)
        guard case .list(let inner)? = outer?.items.first?.blocks.last else {
            Issue.record("expected nested list")
            return
        }
        #expect(inner.isLoose)
        // A blank line before a nested list in an item is "between blocks".
        #expect(onlyList(parse("- a\n\n  - b"))?.isLoose == true)
        // Trailing blank lines after the last item are not looseness.
        #expect(onlyList(parse("- a\n- b\n\n"))?.isLoose == false)
        // Blank lines inside fenced code do not count.
        #expect(onlyList(parse("- a\n  ```\n  x\n\n  y\n  ```\n- b"))?.isLoose == false)
    }

    @Test("blank line then a non-indented line ends the list")
    func listEnds() {
        #expect(parse("- a\n\nparagraph") == [bullet([para("a")]), para("paragraph")])
        #expect(parse("- a\n\n# H") == [bullet([para("a")]), heading(1, "H")])
        #expect(parse("1. a\n\n   continued") == [ordered(from: 1, [para("a"), para("continued")], loose: true)])
    }

    @Test("lazy continuation lines extend the item paragraph")
    func lazyContinuation() {
        #expect(parse("- a\nlazy\n- b") == [bullet([para("a\nlazy")], [para("b")])])
        #expect(parse("- a\n  indented\n- b") == [bullet([para("a\nindented")], [para("b")])])
        // A block start is not a lazy continuation.
        #expect(parse("- a\n# H") == [bullet([para("a")]), heading(1, "H")])
        #expect(parse("- a\n> q") == [bullet([para("a")]), .quote([para("q")])])
    }

    @Test("items with several blocks")
    func multiBlockItems() {
        let md = "- intro\n\n  ```swift\n  let x = 1\n  ```\n\n  closing\n- next"
        #expect(parse(md) == [bullet(
            [para("intro"), code("let x = 1", "swift"), para("closing")],
            [para("next")],
            loose: true
        )])
        #expect(parse("1. a\n   > quote\n2. b") == [ordered(from: 1, [para("a"), .quote([para("quote")])], [para("b")])])
        #expect(parse("- # Heading\n  text") == [bullet([heading(1, "Heading"), para("text")])])
    }

    @Test("empty items")
    func emptyItems() {
        #expect(parse("-\n- b") == [bullet([], [para("b")])])
        #expect(parse("1.\n2. b") == [ordered(from: 1, [], [para("b")])])
        #expect(parse("- \n  text") == [bullet([para("text")])])
        #expect(parse("-\n\n  text") == [bullet([]), para("text")])
    }

    @Test("task lists")
    func taskLists() {
        let list = onlyList(parse("- [ ] todo\n- [x] done\n- [X] DONE\n- plain"))
        #expect(list?.items.map(\.checked) == [false, true, true, nil])
        #expect(list?.items[0].blocks == [para("todo")])
        #expect(list?.items[1].blocks == [para("done")])
        #expect(list?.items[3].blocks == [para("plain")])

        // Ordered task list.
        #expect(onlyList(parse("1. [x] a\n2. [ ] b"))?.items.map(\.checked) == [true, false])
        // Nested task with continuation text.
        let nested = onlyList(parse("- [ ] parent\n  - [x] child"))
        #expect(nested?.items.first?.checked == false)
        guard case .list(let child)? = nested?.items.first?.blocks.last else {
            Issue.record("expected nested task list")
            return
        }
        #expect(child.items.first?.checked == true)
    }

    @Test("things that are not task markers")
    func notTasks() {
        #expect(onlyList(parse("- [x]no space"))?.items.first?.checked == nil)
        #expect(onlyList(parse("- [] empty"))?.items.first?.checked == nil)
        #expect(onlyList(parse("- [y] other"))?.items.first?.checked == nil)
        #expect(onlyList(parse("- [link](http://x.y)"))?.items.first?.checked == nil)
        // Only the first paragraph of an item can carry the marker.
        #expect(onlyList(parse("- text [x] mid"))?.items.first?.checked == nil)
    }

    @Test("a bare task marker is an empty checked/unchecked item")
    func bareTask() {
        #expect(onlyList(parse("- [ ]"))?.items == [MarkdownList.Item(checked: false, blocks: [])])
        #expect(onlyList(parse("- [x]"))?.items == [MarkdownList.Item(checked: true, blocks: [])])
    }

    @Test("lists inside quotes and tables/code inside lists")
    func containers() {
        #expect(parse("> 1. a\n> 2. b") == [.quote([ordered(from: 1, [para("a")], [para("b")])])])
        let table = MarkdownTable(alignments: [.leading, .leading], header: ["a", "b"], rows: [["1", "2"]])
        #expect(parse("- | a | b |\n  |---|---|\n  | 1 | 2 |") == [bullet([.table(table)])])
        // Five spaces after the marker: only one belongs to the marker, the rest is indented code.
        #expect(parse("-     code?") == [bullet([code("code?")])])
    }

    @Test("tabs after the marker and as indentation")
    func tabs() {
        #expect(parse("-\ta\n-\tb") == [bullet([para("a")], [para("b")])])
        #expect(parse("- a\n\t- b") == [bullet([para("a"), bullet([para("b")])])])
    }

    @Test("absurd nesting is capped instead of overflowing the stack")
    func deepNesting() {
        let depth = 300
        let list = (0..<depth).map { String(repeating: "  ", count: $0) + "- item" }.joined(separator: "\n")
        #expect(!parse(list).isEmpty)
        let quotes = String(repeating: "> ", count: depth) + "deep"
        #expect(!parse(quotes).isEmpty)
        let mixed = String(repeating: "> - ", count: depth) + "deep"
        #expect(!parse(mixed).isEmpty)
    }
}
