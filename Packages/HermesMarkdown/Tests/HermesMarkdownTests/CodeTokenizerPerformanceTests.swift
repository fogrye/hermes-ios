import Foundation
import Testing
import HermesMarkdown

/// Constructs that open something and never close it, or look ahead and fail. A quadratic scanner takes
/// minutes on 40 KB of any of these, so the generous time bounds below only trip on a real regression.
private let unterminated = [
    "\"abc", "'abc", "`abc", "\"\"\"abc", "'''abc", "/* abc", "// abc", "# abc", "-- abc", "<!-- abc", "<a b=\"c",
    "<a b=", "${abc", "$(abc", "#{abc", "\"#{abc", "\"${abc", "\"\\(abc", "=begin\nabc\n", "<<EOF\nabc\n", "<<<EOT\nabc\n",
    "--[[ abc", "--[=[ abc", "[[abc", "[=[abc", "{- abc", "{-# abc", "''abc", "~r/abc", "~w(abc", "%w[abc", "<# abc",
    "@\"\nabc\n", "[string", "[a](b", "[a][b", "[a", "<http://abc", "`a", "``a", "```a\nb\n", "~~~a\nb\n", "$(a ", "${a ",
    "a { b: c ", "a { b ", "a { (b ", "url(a ", "#{$a ", "\\\\abc\n", "r#\"abc", "'a", "'\\u{", "@@ -1 +1 @@\n--- a\n",
    "[a\n", "a = [1, 2,\n", "a = { b = ", "x = \"\"\"abc", "ENV A=b \\\n", "all: b \\\n", "\t$(shell a ", "[[a", "-Path ",
    "<<-EOF\n\tabc\n", "{-# LANGUAGE ", "a.b.", "--- a\n+++ b\n", "{ ", "( ", "[ ", "} ", ") ", "] ", "<", "<<", "$", "@", "~",
]

private let size = 20_000

@Suite("CodeTokenizer – linear time")
struct CodeTokenizerPerformanceTests {
    /// Elapsed seconds of one tokenize call; the work itself is the iteration bound.
    private func measure(_ code: String, _ language: String) -> (seconds: Double, tokens: [CodeToken]) {
        let clock = ContinuousClock()
        var tokens: [CodeToken] = []
        let elapsed = clock.measure { tokens = CodeTokenizer.tokenize(code, language: language) }
        let parts = elapsed.components
        return (Double(parts.seconds) + Double(parts.attoseconds) / 1e18, tokens)
    }

    @Test("repeated unterminated constructs stay linear in every language", arguments: CodeLanguages.supportedLanguageNames)
    func repeatedUnterminated(_ language: String) {
        for fragment in unterminated {
            let code = String(String(repeating: fragment, count: size / max(1, fragment.utf8.count) + 1).prefix(size))
            let (seconds, tokens) = measure(code, language)
            #expect(seconds < 1.5, "\(language) took \(seconds)s on \(fragment.debugDescription)")
            // Tokens partition the input, so there can never be more of them than bytes.
            #expect(tokens.count <= code.utf8.count)
            #expect(codeJoined(tokens) == code, "\(language) \(fragment.debugDescription)")
        }
    }

    @Test("a 200 KB mix of every construct is processed in bounded time", arguments: CodeLanguages.supportedLanguageNames)
    func largeMix(_ language: String) {
        var code = ""
        var index = 0
        while code.utf8.count < 200_000 {
            code += unterminated[index % unterminated.count] + "\n"
            index += 7
        }
        let (seconds, tokens) = measure(code, language)
        #expect(seconds < 5, "\(language) took \(seconds)s")
        #expect(tokens.count <= code.utf8.count)
        #expect(codeJoined(tokens) == code, "\(language)")
    }

    @Test("a long realistic line per language family stays linear")
    func longLines() {
        let lines: [(String, String)] = [
            ("css", "a{b:c;}"), ("scss", "a{b:#{$c};}"), ("sass", "a\n  b: c\n"), ("makefile", "a: b\n\tc $(d)\n"),
            ("markdown", "`a` [b](c) <d> "), ("toml", "a = { b = 1, c = [1, 2] }\n"), ("ini", "a = b ; c\n"),
            ("dockerfile", "RUN a \\\n  b\n"), ("diff", "+a\n-b\n c\n"), ("yaml", "a: [b, c]\n"), ("ruby", "a = %w[b c] # d\n"),
        ]
        for (language, unit) in lines {
            let code = String(repeating: unit, count: 200_000 / unit.utf8.count)
            let (seconds, tokens) = measure(code, language)
            #expect(seconds < 5, "\(language) took \(seconds)s")
            #expect(codeJoined(tokens) == code, "\(language)")
        }
    }
}
