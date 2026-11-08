import Foundation
import SwiftUI
import Testing
import HermesMarkdown
@testable import HermesMarkdownUI

/// Renders a view off-screen and returns its pixel size (nil when nothing was drawn).
@MainActor
private func renderedSize<V: View>(_ view: V, width: CGFloat = 390) -> CGSize? {
    let renderer = ImageRenderer(content: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
    renderer.scale = 1
    guard let image = renderer.cgImage else { return nil }
    return CGSize(width: image.width, height: image.height)
}

let fixtureDocument = """
# Heading one

## Heading two

### Heading three

Paragraph with **bold**, *italic*, ~~strike~~, `inline code` and a [link](https://example.com). \
A bare URL https://example.org/path?q=1, followed by prose.
Soft break line.

1. First item
2. Second item
   - nested bullet
   - another bullet
     1. deep ordered
3. Third item

- [x] done task
- [ ] open task

> A quoted paragraph
> > nested quote

| Name | Count | Note |
|:-----|:-----:|-----:|
| apple | 3 | tasty |
| a very long cell that should wrap instead of stretching the whole table beyond reason when it is rendered | 10 | `code` |

```swift
struct Greeter {
    let name: String
    func hello() -> String { "Hello, \\(name)" } // greet
}
```

```
no language block
```

$$
E = mc^2
$$

---

Closing paragraph.
"""

@Suite("HermesMarkdownUI – rendering")
@MainActor
struct MarkdownRenderTests {
    @Test("a fixture document renders in both styles")
    func smokeRender() throws {
        let message = try #require(renderedSize(MarkdownView(fixtureDocument)))
        let reasoning = try #require(renderedSize(MarkdownView(fixtureDocument, style: .reasoning)))
        #expect(message.width == 390)
        #expect(message.height > 400)
        // The reasoning preset is more compact.
        #expect(reasoning.height < message.height)
    }

    @Test("empty and whitespace-only text renders nothing")
    func emptyRender() {
        #expect(renderedSize(MarkdownView("")) == nil)
        #expect(renderedSize(MarkdownView("   \n\n  ")) == nil)
    }

    @Test("more content is taller")
    func growth() throws {
        let one = try #require(renderedSize(MarkdownView("One paragraph.")))
        let three = try #require(renderedSize(MarkdownView("One.\n\nTwo.\n\nThree.")))
        #expect(three.height > one.height * 2)
    }

    @Test("a streaming prefix of every length renders")
    func streamingPrefixes() {
        for length in stride(from: 0, through: fixtureDocument.count, by: 37) {
            let text = String(fixtureDocument.prefix(length))
            let size = renderedSize(MarkdownView(text))
            #expect((size != nil) == !text.allSatisfy(\.isWhitespace), "prefix length \(length)")
        }
    }

    @Test("long table cells wrap instead of widening the table without bound")
    func tableWraps() throws {
        let short = "| a | b |\n|---|---|\n| 1 | 2 |"
        let longText = String(repeating: "word ", count: 80)
        let long = "| a | b |\n|---|---|\n| \(longText) | 2 |"
        let shortSize = try #require(renderedSize(MarkdownTableView(table: onlyTable(parse(short))!, style: .message), width: 800))
        let longSize = try #require(renderedSize(MarkdownTableView(table: onlyTable(parse(long))!, style: .message), width: 800))
        #expect(longSize.height > shortSize.height * 2)
    }

    @Test("code block renders header and highlighted body")
    func codeBlock() throws {
        let size = try #require(renderedSize(CodeBlockView(code: "let x = 1\nlet y = 2", language: "swift")))
        // Header bar + two code lines.
        #expect(size.height > 70)
    }

    @Test("an html block whose fence is still open is a stand-in of the card's height, showing the code's tail")
    func openPreviewIsStandIn() throws {
        let source = (1...200).map { "<p>line \($0)</p>" }.joined(separator: "\n")
        let size = try #require(renderedSize(CanvasCard(source: source, kind: .html, style: .message, isWriting: true)))
        #expect(size.height == CanvasCard.baseHeight)
        let tail = CanvasCard.tail(of: source)
        #expect(tail.hasSuffix("<p>line 200</p>"))
        #expect(tail.split(separator: "\n").count == 10)
        #expect(CanvasCard.tail(of: "a\nb") == "a\nb")
    }

    @Test("the stand-in is the same size whatever the page is called, and for an svg")
    func cardHasOneSize() throws {
        let page = "<!doctype html><title>Pizza prices</title><h1>Hi</h1>"
        let sizes = try [
            CanvasCard(source: page, kind: .html, style: .message, isWriting: true),
            CanvasCard(source: "<p>no name</p>", kind: .html, style: .message, isWriting: true),
            CanvasCard(source: "<svg viewBox=\"0 0 1 1\"></svg>", kind: .svg, style: .message, isWriting: true),
        ].map { try #require(renderedSize($0)).height }
        #expect(Set(sizes) == [CanvasCard.baseHeight])
    }

    @Test("a streaming view renders identically to a settled one")
    func streamingFlagRenders() throws {
        let settled = try #require(renderedSize(MarkdownView(fixtureDocument)))
        let streaming = try #require(renderedSize(MarkdownView(fixtureDocument, isStreaming: true)))
        #expect(streaming == settled)
    }

    @Test("MarkdownView equality is by text and style")
    func equality() {
        let first = MarkdownView("a")
        let second = MarkdownView("a")
        #expect(first == second)
        #expect(MarkdownView("a") != MarkdownView("b"))
        #expect(MarkdownView("a") != MarkdownView("a", style: .reasoning))
    }
}

@Suite("HermesMarkdownUI – inline rendering")
@MainActor
struct InlineRendererTests {
    private let font = Font.system(.callout, design: .monospaced)

    private func runs(_ source: String) -> [(text: String, run: AttributedString.Runs.Run)] {
        let attributed = InlineRenderer.render(source, codeFont: font)
        return attributed.runs.map { (String(attributed[$0.range].characters), $0) }
    }

    @Test("emphasis, strong and strikethrough map to presentation intents")
    func intents() {
        let r = runs("a **b** *c* ~~d~~")
        #expect(r.first { $0.text == "b" }?.run.inlinePresentationIntent == .stronglyEmphasized)
        #expect(r.first { $0.text == "c" }?.run.inlinePresentationIntent == .emphasized)
        #expect(r.first { $0.text == "d" }?.run.inlinePresentationIntent == .strikethrough)
        #expect(r.first { $0.text == "a " }?.run.inlinePresentationIntent == nil)
    }

    @Test("inline code gets the monospaced font and a tinted background")
    func inlineCode() throws {
        let r = runs("use `swift build` now")
        let code = try #require(r.first { $0.text == "swift build" })
        #expect(code.run.inlinePresentationIntent == .code)
        #expect(code.run.font != nil)
        #expect(code.run.backgroundColor != nil)
        let plain = try #require(r.first { $0.text == "use " })
        #expect(plain.run.backgroundColor == nil)
    }

    @Test("markdown links keep their destination")
    func links() throws {
        let r = runs("see [docs](https://example.com/a)")
        let link = try #require(r.first { $0.text == "docs" })
        #expect(link.run.link == URL(string: "https://example.com/a"))
    }

    @Test("bare URLs become links without trailing punctuation")
    func bareURLs() {
        let r = runs("go to https://example.org/path?q=1, then (https://a.b/c) and http://x.y.")
        let links = r.compactMap { $0.run.link }
        #expect(links == [
            URL(string: "https://example.org/path?q=1")!,
            URL(string: "https://a.b/c")!,
            URL(string: "http://x.y")!,
        ])
    }

    @Test("URLs inside code spans and markdown links are not re-linkified")
    func noDoubleLinks() {
        let r = runs("`https://code.example` and [t](https://real.example)")
        let links = r.compactMap { $0.run.link }
        #expect(links == [URL(string: "https://real.example")!])
    }

    @Test("whitespace and line breaks are preserved")
    func whitespace() {
        let attributed = InlineRenderer.render("a  b\nc", codeFont: font)
        #expect(String(attributed.characters) == "a  b\nc")
    }

    @Test("odd or unparseable input degrades to its literal text", arguments: [
        ("", ""),
        ("*", "*"),
        ("**unclosed", "**unclosed"),
        ("[a](", "[a]("),
        ("`", "`"),
        ("<b>raw</b>", "<b>raw</b>"),
        ("\\", "\\"),
        ("![img](x)", "img"),
        ("a\u{FFFF}b", "a\u{FFFF}b"),
    ])
    func fallbacks(_ source: String, _ expected: String) {
        #expect(String(InlineRenderer.render(source, codeFont: font).characters) == expected)
    }

    @Test("links with schemes other than http, https and mailto are not tappable", arguments: [
        "[call](tel:+15551234567)", "[text](sms:123)", "[app](myapp://open?x=1)", "[js](javascript:alert(1))",
        "[rel](/relative/path)", "[file](file:///etc/passwd)",
    ])
    func unsafeLinks(_ source: String) {
        let attributed = InlineRenderer.render(source, codeFont: font)
        #expect(attributed.runs.allSatisfy { $0.link == nil })
        // The visible label survives.
        #expect(!String(attributed.characters).isEmpty)
    }

    @Test("http, https and mailto links stay tappable", arguments: [
        ("[a](http://x.y/a)", "http://x.y/a"),
        ("[a](https://x.y/a?q=1#f)", "https://x.y/a?q=1#f"),
        ("[a](HTTPS://X.Y/A)", "HTTPS://X.Y/A"),
        ("[a](mailto:me@x.y)", "mailto:me@x.y"),
    ])
    func safeLinks(_ source: String, _ destination: String) {
        let attributed = InlineRenderer.render(source, codeFont: font)
        #expect(attributed.runs.compactMap(\.link) == [URL(string: destination)!])
    }

    @Test("URL matcher boundaries", arguments: [
        ("see https://a.b/c.", ["https://a.b/c"]),
        ("(https://a.b/c)", ["https://a.b/c"]),
        ("https://a.b/(x)", ["https://a.b/(x)"]),
        ("xhttps://a.b", []),
        ("https://", []),
        ("http://a.b https://c.d", ["http://a.b", "https://c.d"]),
        ("<https://a.b>", ["https://a.b"]),
        ("ftp://a.b", []),
    ])
    func urlMatcher(_ text: String, _ expected: [String]) {
        #expect(InlineRenderer.urlMatches(in: text).map(\.url.absoluteString) == expected)
    }

    @Test("plain text keeps Markdown characters verbatim and links only its bare URLs")
    func plainText() {
        let source = "*not bold* [not a link](x) see https://example.com/a, ok"
        let attributed = InlineRenderer.linkified(plain: source)
        #expect(String(attributed.characters) == source)
        #expect(attributed.runs.compactMap(\.link) == [URL(string: "https://example.com/a")!])
        #expect(InlineRenderer.linkified(plain: "no urls here").runs.allSatisfy { $0.link == nil })
    }

    @Test("link menu display strings", arguments: [
        ("https://www.apple.com/iphone?x=1", "apple.com", "https://www.apple.com/iphone?x=1"),
        ("https://example.com", "example.com", "https://example.com"),
        ("mailto:me@x.y", "me@x.y", "me@x.y"),
        ("mailto:me%2Btag@x.y?subject=Hi", "me+tag@x.y", "me+tag@x.y"),
    ])
    func linkText(_ link: String, _ title: String, _ copied: String) throws {
        let url = try #require(URL(string: link))
        #expect(LinkText.title(for: url) == title)
        #expect(LinkText.copyText(for: url) == copied)
    }

    @Test("paragraphs with links, in lists, quotes and tables, lay out")
    func linkedBlocksRender() throws {
        let markdown = """
        A [link](https://example.com) and https://example.org inside prose.

        - item with [a link](https://example.com/x)

        > quoted https://example.net

        | a | b |
        |---|---|
        | [c](https://example.com) | d |
        """
        let size = try #require(renderedSize(MarkdownView(markdown)))
        #expect(size.height > 100)
        #expect(renderedSize(LinkedText("see https://example.com now")) != nil)
    }
}

@Suite("HermesMarkdownUI – parse cache and highlighting")
@MainActor
struct MarkdownSupportTests {
    @Test("the cache returns exactly what the parser produces, repeatedly")
    func parseCache() {
        let text = fixtureDocument
        let expected = MarkdownParser.parse(text)
        #expect(MarkdownParseCache.blocks(for: text) == expected)
        #expect(MarkdownParseCache.blocks(for: text) == expected)
        #expect(MarkdownParseCache.blocks(for: "").isEmpty)
        // Distinct texts never collide.
        #expect(MarkdownParseCache.blocks(for: "# a") != MarkdownParseCache.blocks(for: "# b"))
    }

    @Test("streaming parses stay out of the shared cache; settled text is cached")
    func cachePolicy() {
        let streamed = "# streamed \(UUID().uuidString)"
        let memo = StreamingParseMemo()
        #expect(memo.blocks(for: streamed) == MarkdownParser.parse(streamed))
        #expect(MarkdownParseCache.cachedBlocks(for: streamed) == nil)
        // The memo serves the same text again and follows growth.
        #expect(memo.blocks(for: streamed) == MarkdownParser.parse(streamed))
        let grown = streamed + "\n\nmore"
        #expect(memo.blocks(for: grown) == MarkdownParser.parse(grown))
        #expect(MarkdownParseCache.cachedBlocks(for: grown) == nil)

        // Settled text is cached, and a streaming view that settles reuses the cached parse.
        let settled = "## settled \(UUID().uuidString)"
        #expect(MarkdownParseCache.cachedBlocks(for: settled) == nil)
        let blocks = MarkdownParseCache.blocks(for: settled)
        #expect(MarkdownParseCache.cachedBlocks(for: settled) == blocks)
        #expect(StreamingParseMemo().blocks(for: settled) == blocks)
    }

    @Test("highlighting colors tokens and keeps the text intact")
    func highlight() {
        let source = "let x = \"s\" // c\nfoo"
        let attributed = CodeBlockView.highlight(source, language: "swift")
        #expect(String(attributed.characters) == source)
        func color(of text: String) -> Color? {
            attributed.runs.first { String(attributed[$0.range].characters) == text }?.foregroundColor
        }
        #expect(color(of: "let") == CodeBlockView.color(for: .keyword))
        #expect(color(of: "\"s\"") == CodeBlockView.color(for: .string))
        #expect(color(of: "// c") == CodeBlockView.color(for: .comment))
        #expect(CodeBlockView.color(for: .plain) == nil)
        #expect(CodeBlockView.color(for: .keyword) != CodeBlockView.color(for: .string))
    }

    @Test("unknown languages and huge blocks are left uncolored")
    func plainFallbacks() {
        let unknown = CodeBlockView.highlight("let x = 1", language: "zzz")
        #expect(unknown.runs.allSatisfy { $0.foregroundColor == nil })
        let huge = String(repeating: "let x = 1\n", count: CodeBlockView.highlightLimit / 5)
        let attributed = CodeBlockView.highlight(huge, language: "swift")
        #expect(attributed.runs.allSatisfy { $0.foregroundColor == nil })
        #expect(String(attributed.characters) == huge)
    }

    @Test("code blocks compare by content")
    func codeBlockEquality() {
        let first = CodeBlockView(code: "a", language: "swift")
        let second = CodeBlockView(code: "a", language: "swift")
        #expect(first == second)
        #expect(CodeBlockView(code: "a", language: "swift") != CodeBlockView(code: "b", language: "swift"))
        #expect(CodeBlockView(code: "a", language: "swift") != CodeBlockView(code: "a", language: nil))
    }
}
