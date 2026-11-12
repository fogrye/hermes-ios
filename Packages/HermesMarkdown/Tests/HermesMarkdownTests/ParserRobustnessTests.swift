import Foundation
import Testing
import HermesMarkdown

@Suite("MarkdownParser – streaming, scale and robustness")
struct ParserRobustnessTests {
    static let sample = """
    # Title

    Intro paragraph with **bold**, *italic*, `code` and a [link](https://example.com).
    Second line of the paragraph.

    1. First
    2. Second
       - nested a
       - nested b
    3. Third

    - [ ] todo
    - [x] done

    > quoted *text*
    > > nested quote

    | Col A | Col B | Col C |
    |:------|:-----:|------:|
    | a1 | b1 | c1 |
    | a2 | b2 | c2 |

    ```swift
    struct S { let x = 1 }
    ```

    Setext
    ------

    ---

    $$
    a^2 + b^2 = c^2
    $$

        indented code

    Last paragraph.
    """

    /// Parsing every prefix of a document (as a stream would deliver it) never crashes, and any
    /// prefix with visible text produces at least one block.
    @Test("every prefix of a document parses")
    func everyPrefixParses() {
        for end in Self.sample.indices {
            let prefix = String(Self.sample[...end])
            let blocks = parse(prefix)
            #expect(blocks.isEmpty == prefix.allSatisfy(\.isWhitespace), "prefix: \(prefix.debugDescription)")
        }
    }

    /// At every blank-line boundary the prefix parses to exactly the leading blocks of the full
    /// document, so a finished block is never reinterpreted while later ones stream in.
    @Test("prefixes ending at a blank line equal the leading blocks of the full parse")
    func boundaryPrefixes() {
        let full = parse(Self.sample)
        #expect(full.count == 12)
        var searchStart = Self.sample.startIndex
        var previousCount = 0
        var boundaries = 0
        while let blank = Self.sample.range(of: "\n\n", range: searchStart..<Self.sample.endIndex) {
            let blocks = parse(String(Self.sample[..<blank.upperBound]))
            #expect(blocks == Array(full.prefix(blocks.count)))
            #expect(blocks.count > previousCount)
            previousCount = blocks.count
            boundaries += 1
            searchStart = blank.upperBound
        }
        #expect(boundaries == 11)
        #expect(previousCount == 11)
    }

    @Test("finished leading blocks are stable while the tail streams")
    func leadingBlocksStable() {
        let head = "# Title\n\nFirst paragraph.\n\n```swift\nlet a = 1\n```\n\n"
        let expectedHead = [heading(1, "Title"), para("First paragraph."), code("let a = 1", "swift")]
        let tails: [(String, Int)] = [
            ("Se", 4), ("Second para", 4), ("Second paragraph.\n\n- it", 5),
            ("| a | b |", 4), ("| a | b |\n|--", 4), ("```py\nx", 4),
        ]
        for (tail, count) in tails {
            let blocks = parse(head + tail)
            #expect(Array(blocks.prefix(3)) == expectedHead, "tail: \(tail)")
            #expect(blocks.count == count, "tail: \(tail)")
        }
    }

    @Test("sample document parses to the expected block kinds")
    func sampleStructure() {
        let kinds = parse(Self.sample).map { block -> String in
            switch block {
            case .heading(let level, _): "h\(level)"
            case .paragraph: "p"
            case .codeBlock(let language, _): "code:\(language ?? "-")"
            case .quote: "quote"
            case .list(let list): list.start == nil ? "ul" : "ol"
            case .table: "table"
            case .directive: "directive"
            case .thematicBreak: "hr"
            }
        }
        #expect(kinds == ["h1", "p", "ol", "ul", "quote", "table", "code:swift", "h2", "hr", "code:math", "code:-", "p"])
    }

    // MARK: Performance

    static func document(sections: Int) -> String {
        var out = ""
        for n in 1...sections {
            out += """
            ## Section \(n)

            Some **prose** with `inline code`, a [link](https://example.com/\(n)) and a long enough line to \
            look like a real assistant answer that wraps a few times when rendered on a phone screen.

            - item one
            - item two with *emphasis*
              - nested item
            1. ordered
            2. list

            | Name | Value |
            |------|------:|
            | a | 1 |
            | b | 2 |

            ```python
            def f(x):
                return x * \(n)
            ```

            > a quote

            """
        }
        return out
    }

    @Test("a 50 KB document parses into the expected blocks")
    func parse50KB() {
        let sections = 160
        let doc = Self.document(sections: sections)
        #expect(doc.utf8.count >= 50_000)
        let blocks = parse(doc)
        // Per section: heading, paragraph, bullet list, ordered list, table, code, quote.
        #expect(blocks.count == sections * 7)
        #expect(blocks[0] == heading(2, "Section 1"))
        #expect(blocks.last == .quote([para("a quote")]))
        #expect(onlyTable([blocks[4]])?.rows == [["a", "1"], ["b", "2"]])
        #expect(blocks[5] == code("def f(x):\n    return x * 1", "python"))
    }

    struct Pathological: Sendable, CustomTestStringConvertible {
        let name: String
        let input: String
        let expectedBlockCount: Int
        var testDescription: String { name }
        init(_ name: String, _ input: String, blocks: Int) {
            self.name = name
            self.input = input
            self.expectedBlockCount = blocks
        }
    }

    /// Inputs that would blow up a backtracking or quadratic parser. Each must parse to the exact
    /// structure below (the test runner's own timeout catches a hang).
    @Test("pathological inputs parse to the expected structure", arguments: [
        Pathological("long single line", String(repeating: "a ", count: 200_000), blocks: 1),
        Pathological("many emphasis markers", String(repeating: "*_`~[]()<>|\\", count: 20_000), blocks: 1),
        Pathological("many pipes", String(repeating: "| ", count: 100_000), blocks: 1),
        Pathological("many empty list items", String(repeating: "-\n", count: 50_000), blocks: 1),
        Pathological("many ordered items", (1...20_000).map { "\($0). item" }.joined(separator: "\n"), blocks: 1),
        Pathological("many quote markers", String(repeating: ">", count: 100_000), blocks: 1),
        Pathological("many blank lines", String(repeating: "\n", count: 200_000), blocks: 0),
        Pathological("many fences", String(repeating: "```\n", count: 30_000), blocks: 15_000),
        Pathological("many setext candidates", String(repeating: "x\n---\n", count: 30_000), blocks: 30_000),
        Pathological("big table", "| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 30_000), blocks: 1),
        Pathological("deep indentation", (0..<300).map { String(repeating: " ", count: $0) + "- x" }.joined(separator: "\n"), blocks: 1),
        Pathological("many header lines", String(repeating: "| a | b |\n", count: 30_000), blocks: 1),
    ])
    func pathological(_ sample: Pathological) {
        #expect(parse(sample.input).count == sample.expectedBlockCount)
    }

    @Test("list and table sizes survive scale")
    func scaleCounts() {
        let items = onlyList(parse((1...20_000).map { "\($0). item" }.joined(separator: "\n")))
        #expect(items?.items.count == 20_000)
        #expect(items?.start == 1)
        let table = onlyTable(parse("| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 30_000)))
        #expect(table?.rows.count == 30_000)
        #expect(parse(String(repeating: "x\n---\n", count: 100)).allSatisfy { $0 == heading(2, "x") })
    }
}
