import Testing
import HermesMarkdown

@Suite("CodeTokenizer – stylesheets and Markdown")
struct CodeTokenizerStyleTests {
    @Test("css: at-rules, selectors, properties, colors, units, url, strings")
    func css() {
        let t = codeTokens(#"""
        @import url(foo.css);
        :root { --main-color: #06c; }
        a.btn:hover, #id > p { color: #fff; margin: -1.5em 10px 0 .5rem; background: url(data:image/png;base64,xx) no-repeat; }
        @media (min-width: 600px) and (max-width: 100px) {
          .x { width: calc(100% - 10px) !important; content: "a\"b"; }
        }
        /* comment */
        """#, "css")
        #expect(codeTexts(.keyword, in: t) == [
            "@import", ":root", "a.btn:hover", "#id", "p", "@media", "and", ".x", "!important",
        ])
        #expect(codeTexts(.type, in: t) == [
            "--main-color", "color", "margin", "background", "min-width", "max-width", "width", "content",
        ])
        #expect(codeTexts(.number, in: t) == [
            "#06c", "#fff", "-1.5em", "10px", "0", ".5rem", "600px", "100px", "100%", "10px",
        ])
        #expect(codeTexts(.string, in: t) == ["foo.css", "data:image/png;base64,xx", #""a\"b""#])
        #expect(codeTexts(.comment, in: t) == ["/* comment */"])
    }

    @Test("css: // is not a comment, but url schemes and plain css never swallow the file")
    func cssNoLineComments() {
        let t = codeTokens("a { background: url(http://x/y.png); } // not a comment\nb { color: red }", "css")
        #expect(codeTexts(.comment, in: t).isEmpty)
        #expect(codeTexts(.type, in: t) == ["background", "color"])
    }

    @Test("css: hex colors need 3, 4, 6 or 8 digits; ids in selectors stay selectors")
    func cssColors() {
        let t = codeTokens("#abc { color: #abcd; background: #abcdef; border-color: #abcdef12; x: #abcde; y: #ggg }", "css")
        #expect(codeTexts(.number, in: t) == ["#abcd", "#abcdef", "#abcdef12"])
        #expect(codeTexts(.keyword, in: t) == ["#abc"])
    }

    @Test("scss: variables, mixins, nesting, interpolation, // comments")
    func scss() {
        let t = codeTokens("""
        $primary: #333;
        @mixin foo($a: 10px) { width: $a; }
        .a { &:hover { color: red; } @include foo(5px); // line comment
          width: #{$a}px; }
        /* block */
        """, "scss")
        #expect(codeTexts(.comment, in: t) == ["// line comment", "/* block */"])
        #expect(codeTexts(.keyword, in: t) == ["@mixin", ".a", "&:hover", "@include"])
        #expect(codeTexts(.type, in: t) == ["$primary", "$a", "width", "$a", "color", "width"])
        #expect(codeTexts(.number, in: t) == ["#333", "10px", "5px"])
    }

    @Test("sass: indentation decides selector versus declaration")
    func sass() {
        let t = codeTokens("$c: red\n.a\n  color: $c\n  &:hover\n    margin: 0 auto\n", "sass")
        #expect(codeTexts(.keyword, in: t) == [".a", "&:hover"])
        #expect(codeTexts(.type, in: t) == ["$c", "color", "$c", "margin"])
        #expect(codeTexts(.number, in: t) == ["0"])
    }

    @Test("less: @variables, mixins, // comments")
    func less() {
        let t = codeTokens("""
        @color: #4D926F;
        .mixin(@a; @b) { width: @a; }
        .b { .mixin(1px; 2px); color: @color; // c
        }
        """, "less")
        #expect(codeTexts(.comment, in: t) == ["// c"])
        #expect(codeTexts(.keyword, in: t) == [".mixin", ".b", ".mixin"])
        #expect(codeTexts(.type, in: t) == ["@color", "@a", "@b", "width", "@a", "color", "@color"])
        #expect(codeTexts(.number, in: t) == ["#4D926F", "1px", "2px"])
    }

    @Test("markdown: headings, lists, quotes, fences, inline code, links, comments")
    func markdown() {
        let t = codeTokens("""
        # Heading
        Some `inline code` and [link](http://x.com) and <https://auto.link>.
        - item one
        1. second
        > quote
        ```swift
        let x = 1
        ```
        ---
        <!-- comment -->
        """, "md")
        #expect(codeTexts(.keyword, in: t) == ["# Heading", "-", "1.", ">", "```", "```", "---"])
        #expect(codeTexts(.type, in: t) == ["[link]", "swift"])
        #expect(codeTexts(.string, in: t) == [
            "`inline code`", "(http://x.com)", "<https://auto.link>", "let x = 1",
        ])
        #expect(codeTexts(.comment, in: t) == ["<!-- comment -->"])
    }

    @Test("markdown: fences keep their body whole, unclosed fences run to the end, backtick runs match by length")
    func markdownFences() {
        let closed = codeTokens("~~~\n# not a heading\n`x\n~~~\nafter", "markdown")
        #expect(codeTexts(.string, in: closed) == ["# not a heading\n`x"])
        #expect(codeTexts(.keyword, in: closed) == ["~~~", "~~~"])

        let open = codeTokens("```\n# body\n", "markdown")
        #expect(codeTexts(.keyword, in: open) == ["```"])
        #expect(codeTexts(.string, in: open) == ["# body\n"])

        let ticks = codeTokens("a `` b`c `` d `e", "mdx")
        #expect(codeTexts(.string, in: ticks) == ["`` b`c ``"])

        // A longer fence is closed only by an equal or longer one.
        let nested = codeTokens("````\n```\ninner\n```\n````\n", "markdown")
        #expect(codeTexts(.string, in: nested) == ["```\ninner\n```"])
    }
}
