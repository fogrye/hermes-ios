import Foundation
import HermesMarkdown
import Testing

@Suite("TeXPlainText")
struct TeXPlainTextTests {
    @Test("symbols, scripts and fractions")
    func basics() {
        #expect(TeXPlainText.convert(#"\alpha + \beta^2"#) == "α + β²")
        #expect(TeXPlainText.convert("x_i") == "xᵢ")
        #expect(TeXPlainText.convert("a_{n+1}") == "aₙ₊₁")
        #expect(TeXPlainText.convert("e^{i\\pi}") == "e^(iπ)")
        #expect(TeXPlainText.convert(#"\frac{a}{b}"#) == "a/b")
        #expect(TeXPlainText.convert(#"\frac{a+b}{c}"#) == "(a+b)/c")
        #expect(TeXPlainText.convert(#"\sqrt{x}"#) == "√x")
        #expect(TeXPlainText.convert(#"\sqrt[3]{x+1}"#) == "3√(x+1)")
        #expect(TeXPlainText.convert(#"x \leq y \neq z"#) == "x ≤ y ≠ z")
        #expect(TeXPlainText.convert(#"\mathbb{R}"#) == "ℝ")
        #expect(TeXPlainText.convert(#"\text{if } x"#) == "if x")
    }

    @Test("unknown commands keep their name, junk never crashes")
    func robustness() {
        #expect(TeXPlainText.convert(#"\sin x"#) == "sin x")
        #expect(TeXPlainText.convert("").isEmpty)
        let junk = ["\\", "{", "}}}", "^", "_", "\\frac{", "\\frac{a}", "\\sqrt[", "a^{",
                    "\\begin{matrix} a & b \\\\ c & d \\end{matrix}"]
        for source in junk { _ = TeXPlainText.convert(source) }
        let deep = String(repeating: "{", count: 500) + "x" + String(repeating: "}", count: 500)
        #expect(TeXPlainText.convert(deep) == "x")
    }

    @Test("commands nested without braces are bounded like braces")
    func commandDepth() {
        for command in ["\\sqrt", "\\frac", "\\mathbb", "^\\sqrt", "_\\frac", "\\text"] {
            let source = String(repeating: command, count: 200_000) + "x"
            _ = TeXPlainText.convert(source)
        }
        // Ordinary nesting stays exact.
        #expect(TeXPlainText.convert(#"\sqrt{\frac{a}{b}}"#) == "√(a/b)")
        #expect(TeXPlainText.convert(#"\frac{\sqrt{x}}{2}"#) == "√x/2")
    }
}
