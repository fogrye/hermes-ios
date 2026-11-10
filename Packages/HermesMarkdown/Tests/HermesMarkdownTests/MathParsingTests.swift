import Testing
import HermesMarkdown

private func math(_ source: String, display: Bool = false) -> InlineMathSegment {
    .math(MathSpan(source: source, display: display))
}

@Suite("InlineMath – delimiters")
struct InlineMathDelimiterTests {
    @Test("dollar and paren delimiters")
    func basics() {
        #expect(InlineMath.segments(in: "so $x^2$ here") == [.text("so "), math("x^2"), .text(" here")])
        #expect(InlineMath.segments(in: #"so \(a_i\) here"#) == [.text("so "), math("a_i"), .text(" here")])
        #expect(InlineMath.segments(in: "$$a+b$$") == [math("a+b", display: true)])
        #expect(InlineMath.segments(in: #"see \[a+b\] ok"#) == [.text("see "), math("a+b", display: true), .text(" ok")])
        #expect(InlineMath.segments(in: "$a$ and $b$") == [math("a"), .text(" and "), math("b")])
    }

    @Test("formula content is trimmed and may hold Markdown characters")
    func content() {
        #expect(InlineMath.segments(in: #"\( x_1 * y_2 \)"#) == [math("x_1 * y_2")])
        #expect(InlineMath.segments(in: "$a_b * c_d$") == [math("a_b * c_d")])
        #expect(InlineMath.segments(in: "$$ \\frac{a}{b} $$") == [math("\\frac{a}{b}", display: true)])
        #expect(InlineMath.segments(in: "$\\alpha$") == [math("\\alpha")])
    }

    @Test("a formula may wrap over a line break but not over a blank line")
    func lineBreaks() {
        #expect(InlineMath.segments(in: "$a +\nb$") == [math("a +\nb")])
        #expect(InlineMath.segments(in: "$a\n\nb$") == [.text("$a\n\nb$")])
    }
}

@Suite("InlineMath – prices and prose")
struct InlineMathProseTests {
    @Test("currency is not math")
    func prices() {
        for text in [
            "costs $5", "$5 and $10", "between $5 and $10 today", "$5, $6 and $7", "pay $20 or $30.",
            "$100", "a $ b", "$ 5 $", "5$ and 6$", "$5 apples and 6$", "US$5 for 3 or 6$",
        ] {
            #expect(InlineMath.segments(in: text) == [.text(text)], "\(text)")
        }
    }

    @Test("a closing dollar followed by a digit does not close")
    func digitAfterClose() {
        #expect(InlineMath.segments(in: "$x$5") == [.text("$x$5")])
        #expect(InlineMath.segments(in: "$x$.") == [math("x"), .text(".")])
    }

    @Test("a dollar before a formula does not swallow it")
    func priceThenFormula() {
        #expect(InlineMath.segments(in: "it costs $5 but $x^2$ is free") == [
            .text("it costs $5 but "), math("x^2"), .text(" is free"),
        ])
    }

    @Test("shell variables")
    func shell() {
        #expect(InlineMath.segments(in: "use $HOME/bin and $PATH") == [.text("use $HOME/bin and $PATH")])
        #expect(InlineMath.segments(in: "echo $1 $2") == [.text("echo $1 $2")])
        #expect(InlineMath.segments(in: "export PATH=$HOME/bin:$PATH") == [.text("export PATH=$HOME/bin:$PATH")])
        #expect(InlineMath.segments(in: "cd $HOME/src:${PWD}") == [.text("cd $HOME/src:${PWD}")])
        // Ordinary formulas still close.
        #expect(InlineMath.segments(in: "$x$ and $y$.") == [math("x"), .text(" and "), math("y"), .text(".")])
    }

    @Test("escaped dollars")
    func escaped() {
        #expect(InlineMath.segments(in: #"\$5 and \$x\$"#) == [.text(#"\$5 and \$x\$"#)])
        #expect(InlineMath.segments(in: #"$a\$b$"#) == [math(#"a\$b"#)])
    }

    @Test("code spans are skipped")
    func code() {
        #expect(InlineMath.segments(in: "`$x$` and $y$") == [.text("`$x$` and "), math("y")])
        #expect(InlineMath.segments(in: "``a $b$ c`` $d$") == [.text("``a $b$ c`` "), math("d")])
        // An unmatched backtick run is literal text; the formula after it still counts.
        #expect(InlineMath.segments(in: "`a $b$") == [.text("`a "), math("b")])
    }

    @Test("unterminated openers stay text (streaming)")
    func unterminated() {
        for text in ["$x^2", "$$x", #"\(x"#, #"\[x"#, "$", "$$", #"\"#, "a $b"] {
            #expect(InlineMath.segments(in: text) == [.text(text)], "\(text)")
        }
    }

    @Test("empty and whitespace-only formulas are not formulas")
    func empty() {
        #expect(InlineMath.segments(in: "$$$$").allSatisfy { if case .math = $0 { false } else { true } })
        #expect(InlineMath.segments(in: #"\( \)"#) == [.text(#"\( \)"#)])
    }

    @Test("oversized formulas stay text")
    func oversized() {
        let big = String(repeating: "x", count: InlineMath.maxSourceBytes + 10)
        #expect(InlineMath.segments(in: "$\(big)$") == [.text("$\(big)$")])
    }

    @Test("no delimiters, empty")
    func plain() {
        #expect(InlineMath.segments(in: "").isEmpty)
        #expect(InlineMath.segments(in: "plain (text) [x]") == [.text("plain (text) [x]")])
        #expect(!InlineMath.mightContainMath("plain (text) [x]"))
        #expect(InlineMath.mightContainMath("a $ b"))
        #expect(InlineMath.mightContainMath(#"a \( b"#))
    }

    @Test("non-ASCII text around formulas")
    func unicode() {
        #expect(InlineMath.segments(in: "Привет $π$ 🎉 мир") == [.text("Привет "), math("π"), .text(" 🎉 мир")])
        #expect(InlineMath.segments(in: "日本語$x$日本語") == [.text("日本語"), math("x"), .text("日本語")])
    }
}

@Suite("InlineMath – placeholders")
struct InlineMathPlaceholderTests {
    @Test("formulas become private-use scalars in order")
    func substitution() {
        let result = InlineMath.substitutingPlaceholders(in: #"**bold $a_1$** and \(b\)"#)
        #expect(result.spans == [MathSpan(source: "a_1", display: false), MathSpan(source: "b", display: false)])
        let scalars = Array(result.text.unicodeScalars)
        #expect(result.text.hasPrefix("**bold "))
        #expect(scalars.compactMap(InlineMath.spanIndex(of:)) == [0, 1])
        #expect(!result.text.contains("$"))
    }

    @Test("text without formulas is untouched")
    func untouched() {
        let result = InlineMath.substitutingPlaceholders(in: "costs $5 only")
        #expect(result.text == "costs $5 only")
        #expect(result.spans.isEmpty)
    }

    @Test("text that already holds placeholder scalars is left alone")
    func collision() {
        let text = "a \u{E000} $x$"
        let result = InlineMath.substitutingPlaceholders(in: text)
        #expect(result.text == text)
        #expect(result.spans.isEmpty)
    }

    @Test("the number of formulas is capped")
    func cap() {
        let text = (0..<(InlineMath.maxSpans + 20)).map { "$x\($0)$" }.joined(separator: " ")
        let result = InlineMath.substitutingPlaceholders(in: text)
        #expect(result.spans.count == InlineMath.maxSpans)
    }

    @Test("many unterminated openers stay linear")
    func linear() {
        let text = String(repeating: "$a ", count: 20_000)
        #expect(InlineMath.segments(in: text).count >= 1)
        let backslashes = String(repeating: #"\("#, count: 20_000)
        #expect(InlineMath.segments(in: backslashes).count >= 1)
    }
}

@Suite("Math blocks – \\[ … \\]")
struct DisplayBracketBlockTests {
    @Test("bracket math blocks become code blocks with the math language")
    func brackets() {
        #expect(parse("\\[\nE = mc^2\n\\]") == [code("E = mc^2", "math")])
        #expect(parse("\\[ E = mc^2 \\]") == [code("E = mc^2", "math")])
        #expect(parse("\\[\na\nb\n\\]\nafter") == [code("a\nb", "math"), para("after")])
        #expect(parse("\\[ x = 1\n+ 2 \\]") == [code("x = 1\n+ 2", "math")])
        #expect(parse("\\[\nx = 1\ny") == [code("x = 1\ny", "math")])
    }

    @Test("a bracket block interrupts a paragraph")
    func interrupts() {
        #expect(parse("text\n\\[\na\n\\]") == [para("text"), code("a", "math")])
    }

    @Test("inside a list item or quote")
    func nested() {
        let blocks = parse("> \\[\n> a\n> \\]")
        #expect(blocks == [.quote([code("a", "math")])])
    }

    @Test("a backslash line that is not math stays a paragraph")
    func notMath() {
        #expect(parse("\\[x") == [code("x", "math")])
        #expect(parse("\\*not math*") == [para("\\*not math*")])
        #expect(parse("\\(x\\) inline") == [para("\\(x\\) inline")])
    }

    @Test("$$ blocks are unchanged")
    func dollars() {
        #expect(parse("$$\nx\n$$") == [code("x", "math")])
        #expect(parse("$$5 and more") == [para("$$5 and more")])
    }

    @Test("a closing delimiter kind must match the opener")
    func mismatch() {
        #expect(parse("\\[\nx\n$$\nstill math\n\\]") == [code("x\n$$\nstill math", "math")])
    }
}
