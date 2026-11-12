import Foundation
import Testing
import HermesMarkdown

/// `::preview{file="…"}`: Hermes Desktop's one core transcript directive (`apps/desktop/src/lib/transcript-directives.ts`,
/// `inline-preview-directive.tsx`). The grammar follows Desktop's tests (`transcript-directives.test.ts`).
@Suite("TranscriptDirectives")
struct TranscriptDirectivesTests {
    private func preview(
        _ file: String, source: String? = nil, extra: [String: String] = [:], open: Bool = false
    ) -> MarkdownBlock {
        .directive(MarkdownDirective(
            name: "preview", attributes: ["file": file].merging(extra) { _, new in new },
            source: source ?? "::preview{file=\"\(file)\"}", isOpen: open
        ))
    }

    private func open(_ source: String) -> MarkdownBlock {
        .directive(MarkdownDirective(name: "preview", attributes: [:], source: source, isOpen: true))
    }

    // MARK: Grammar

    @Test("a directive on its own line is a block of its own, not text")
    func ownLine() {
        let path = "/root/.hermes/cache/reports/patch-status-chart.html"
        #expect(parse("::preview{file=\"\(path)\"}") == [preview(path)])
        #expect(parse("Chart below:\n::preview{file=\"/tmp/a.html\"}\nAnything else?") == [
            para("Chart below:"), preview("/tmp/a.html"), para("Anything else?"),
        ])
    }

    @Test("a directive inside a sentence lifts out of it")
    func inline() {
        #expect(parse("Here it is ::preview{file=\"/tmp/a.html\"} as asked.") == [
            para("Here it is"), preview("/tmp/a.html"), para("as asked."),
        ])
        #expect(parse("**Here** is ::preview{file=\"/tmp/a.html\"}") == [para("**Here** is"), preview("/tmp/a.html")])
    }

    @Test("two directives in one paragraph")
    func several() {
        #expect(parse("::preview{file=\"a.html\"} ::preview{file=\"b.html\"}") == [preview("a.html"), preview("b.html")])
        #expect(parse("::preview{file=\"a.html\"}\n::preview{file=\"b.html\"}") == [preview("a.html"), preview("b.html")])
    }

    /// The one directive of `markdown`, `nil` when it parses to anything else.
    private func only(_ markdown: String) -> MarkdownDirective? {
        let blocks = parse(markdown)
        guard blocks.count == 1, case .directive(let directive) = blocks[0] else { return nil }
        return directive
    }

    @Test("double or single quotes, other attributes kept, keys lowercased, values verbatim")
    func attributes() throws {
        let directive = try #require(only("::preview{File='My Chart_v2.html' height=\"480\" Title=\"A *b* c\"}"))
        #expect(directive.attributes == ["file": "My Chart_v2.html", "height": "480", "title": "A *b* c"])
        #expect(directive.previewFile == "My Chart_v2.html")
        #expect(directive.previewHeight == 480)
        #expect(directive.source == "::preview{File='My Chart_v2.html' height=\"480\" Title=\"A *b* c\"}")
        #expect(!directive.isOpen)
    }

    @Test("a repeated key: the last wins")
    func repeatedKey() throws {
        #expect(try #require(only("::preview{file=\"a.html\" file=\"b.html\"}")).previewFile == "b.html")
    }

    @Test("a value has no escapes: it ends at the next quote, as in Desktop")
    func noEscapes() throws {
        #expect(try #require(only(#"::preview{file="a\"b.html"}"#)).attributes["file"] == #"a\"#)
    }

    @Test("the other quote inside a quoted value is part of it")
    func innerQuote() throws {
        #expect(try #require(only(#"::preview{file="it's.html"}"#)).previewFile == "it's.html")
    }

    @Test("an <https://…> value is the address inside")
    func autolinkForm() throws {
        #expect(try #require(only(#"::preview{file="<https://example.com/a.html>"}"#)).previewFile == "https://example.com/a.html")
    }

    @Test("long signed addresses fit (the body holds up to 2048 bytes)")
    func longValue() {
        let url = "https://cdn.example.com/m.html?Signature=\(String(repeating: "s", count: 900))&Key-Pair-Id=K"
        #expect(parse("::preview{file=\"\(url)\"}") == [preview(url)])
        let tooLong = "::preview{file=\"\(String(repeating: "a", count: 2100)).html\"}"
        #expect(parse(tooLong) == [para(tooLong)])
    }

    // MARK: What stays text

    @Test("an unquoted value is no attribute, so the preview has no file and draws nothing (Desktop's rule)")
    func unquoted() {
        #expect(parse("::preview{file=demo.html}").isEmpty)
        #expect(parse("Look:\n::preview{height=\"300\"}\nDone") == [para("Look:"), para("Done")])
        #expect(parse(#"::preview{file=""}"#).isEmpty)
    }

    @Test("a directive no one claims stays the text it was")
    func unknownDirective() {
        #expect(parse(#"::richui{id="ru-c91286278685"}"#) == [para(#"::richui{id="ru-c91286278685"}"#)])
        #expect(parse(#"::study-tree-node{id="x"}"#) == [para(#"::study-tree-node{id="x"}"#)])
        #expect(parse("::previews{file=\"a.html\"}") == [para("::previews{file=\"a.html\"}")])
        #expect(parse("::preview-x{file=\"a.html\"}") == [para("::preview-x{file=\"a.html\"}")])
        #expect(parse("::Preview{file=\"a.html\"}") == [para("::Preview{file=\"a.html\"}")])
    }

    @Test("a bare ::preview, or one that does not start a word, is text")
    func notADirective() {
        #expect(parse("Use ::preview to draw it") == [para("Use ::preview to draw it")])
        #expect(parse("std::preview{file=\"a.html\"}") == [para("std::preview{file=\"a.html\"}")])
        #expect(parse("a::preview{file=\"a.html\"}") == [para("a::preview{file=\"a.html\"}")])
        #expect(parse("Plain text without one") == [para("Plain text without one")])
    }

    @Test("a malformed brace is text: unclosed, a brace inside, a brace after")
    func malformed() {
        // Unclosed at the very end of the text it could still be streaming: open (shown as written once the reply settles).
        #expect(parse("::preview{file=\"a.html\"\nthen prose") == [open("::preview{file=\"a.html\"\nthen prose")])
        #expect(parse("::preview{file=\"a.html\"\n\nthen prose") == [para("::preview{file=\"a.html\""), para("then prose")])
        #expect(parse("::preview{file=\"a{b}.html\"}") == [para("::preview{file=\"a{b}.html\"}")])
    }

    @Test("a directive in inline code or a fence is code")
    func code() {
        #expect(parse("Write `::preview{file=\"a.html\"}` to draw it") == [para("Write `::preview{file=\"a.html\"}` to draw it")])
        #expect(parse("Write ``::preview{file=\"a.html\"}`` or ` x ` and `::preview{file=\"b.html\"}`.") == [
            para("Write ``::preview{file=\"a.html\"}`` or ` x ` and `::preview{file=\"b.html\"}`."),
        ])
        let fenced = "```\n::preview{file=\"a.html\"}\n```"
        #expect(parse(fenced) == [.codeBlock(language: nil, code: "::preview{file=\"a.html\"}")])
    }

    @Test("a directive after a code span is still one")
    func afterCode() {
        #expect(parse("Use `x` then ::preview{file=\"a.html\"}") == [para("Use `x` then"), preview("a.html")])
    }

    @Test("a table whose header holds one stays a table")
    func table() {
        let blocks = parse("::preview{file=\"/tmp/a.html\"} | x\n--- | ---\n1 | 2")
        #expect(blocks.count == 1)
        #expect(onlyTable(blocks) != nil)
    }

    @Test("headings and indented code are not paragraphs")
    func otherBlocks() {
        #expect(parse("# ::preview{file=\"a.html\"}") == [heading(1, "::preview{file=\"a.html\"}")])
    }

    // MARK: Containers

    @Test("in a quote and in list items the card is a block of the container")
    func containers() {
        #expect(parse("> See ::preview{file=\"a.html\"}") == [.quote([para("See"), preview("a.html")])])
        #expect(parse("- one\n- ::preview{file=\"a.html\"}\n- three") == [
            bullet([para("one")], [preview("a.html")], [para("three")]),
        ])
    }

    // MARK: Streaming

    @Test("a directive still being written at the end of the text is open")
    func openTail() {
        #expect(parse("Chart:\n::preview{file=\"/tmp/a.ht") == [para("Chart:"), open("::preview{file=\"/tmp/a.ht")])
        #expect(parse("::preview{") == [open("::preview{")])
        #expect(parse("Chart:\n::preview") == [para("Chart:"), open("::preview")])
        #expect(parse("Chart ::pre") == [para("Chart"), open("::pre")])
        #expect(parse("Chart:\n::") == [para("Chart:"), open("::")])
        #expect(parse("::preview{file=\"/tmp/a.html\" height=\"4") == [open("::preview{file=\"/tmp/a.html\" height=\"4")])
    }

    @Test("every prefix of a streamed directive shows no raw text")
    func everyPrefix() {
        let text = "Chart below:\n::preview{file=\"/tmp/a.html\" height=\"480\"}\nDone."
        let start = text.range(of: "::")!.lowerBound
        var shown: [String] = []
        for end in text.indices where end >= start {
            let prefix = String(text[..<text.index(after: end)])
            for block in parse(prefix) {
                if case .paragraph(let value) = block { shown.append(value) }
            }
        }
        // Prose only: never a piece of the directive, whatever the cut.
        #expect(!shown.contains { $0.contains("::") || $0.contains("preview") || $0.contains("file=") })
    }

    @Test("the open directive turns into the card without changing the block it sits in")
    func openBecomesCard() {
        let partial = parse("Chart:\n::preview{file=\"/tmp/a.html\"")
        let done = parse("Chart:\n::preview{file=\"/tmp/a.html\"}")
        #expect(partial.count == 2 && done.count == 2)
        #expect(partial[0] == done[0])
        #expect(done[1] == preview("/tmp/a.html"))
    }

    @Test("text that merely ends in a colon or a prefix-like word is untouched")
    func notOpen() {
        #expect(parse("Note:") == [para("Note:")])
        #expect(parse("Ends with std::") == [para("Ends with std::")])
        #expect(parse("Then ::prefix") == [para("Then ::prefix")])
        #expect(parse("Then ::previewing") == [para("Then ::previewing")])
        #expect(parse("::pre text") == [para("::pre text")])
    }

    @Test("only the end of the text can be open")
    func onlyTheEnd() {
        #expect(parse("::preview{file=\"a.ht\n\nMore text") == [para("::preview{file=\"a.ht"), para("More text")])
    }

    @Test("a tail inside inline code is not open")
    func openInCode() {
        #expect(parse("Write `::preview{file=\"a") == [para("Write `::preview{file=\"a")])
    }

    // MARK: Scale

    @Test("a long paragraph full of colons stays linear")
    func linear() {
        let noisy = String(repeating: "a::b :: c ", count: 4000) + "::preview{file=\"x.html\"}"
        let started = Date()
        let blocks = parse(noisy)
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(blocks.last == preview("x.html"))
    }

    // MARK: Height

    @Test("height: a whole number held to 120…1200, anything else none")
    func height() {
        #expect(PreviewDirective.height(fromAttribute: "480") == 480)
        #expect(PreviewDirective.height(fromAttribute: " 480 ") == 480)
        #expect(PreviewDirective.height(fromAttribute: "480.0") == 480)
        #expect(PreviewDirective.height(fromAttribute: "10") == 120)
        #expect(PreviewDirective.height(fromAttribute: "5000") == 1200)
        #expect(PreviewDirective.height(fromAttribute: "-3") == 120)
        #expect(PreviewDirective.height(fromAttribute: "480px") == nil)
        #expect(PreviewDirective.height(fromAttribute: "480.5") == nil)
        #expect(PreviewDirective.height(fromAttribute: "tall") == nil)
        #expect(PreviewDirective.height(fromAttribute: "") == nil)
        #expect(PreviewDirective.height(fromAttribute: nil) == nil)
    }

    // MARK: Target

    @Test("what file names: an address, an HTML file or any other file")
    func target() {
        #expect(PreviewDirective.target(of: "/tmp/a.html") == .page(path: "/tmp/a.html"))
        #expect(PreviewDirective.target(of: "out/Chart.HTM") == .page(path: "out/Chart.HTM"))
        #expect(PreviewDirective.target(of: "`/tmp/a.xhtml`") == .page(path: "/tmp/a.xhtml"))
        #expect(PreviewDirective.target(of: "file:///tmp/my%20chart.html") == .page(path: "/tmp/my chart.html"))
        #expect(PreviewDirective.target(of: "/tmp/plot.png") == .file(path: "/tmp/plot.png"))
        #expect(PreviewDirective.target(of: "/tmp/dir/") == .file(path: "/tmp/dir/"))
        #expect(PreviewDirective.target(of: "http://localhost:5173/") == .web(URL(string: "http://localhost:5173/")!))
        #expect(PreviewDirective.target(of: "HTTPS://example.com/a.html") == .web(URL(string: "HTTPS://example.com/a.html")!))
        #expect(PreviewDirective.target(of: "  ") == nil)
    }
}
