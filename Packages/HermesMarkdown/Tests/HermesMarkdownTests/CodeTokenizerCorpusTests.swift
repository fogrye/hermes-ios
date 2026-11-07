import Foundation
import Testing
import HermesMarkdown

/// Every supported language (canonical id) plus the unsupported ones.
private let allLanguages = CodeLanguages.supportedLanguageNames + ["unknown", ""]

/// One sample per syntax family that trips scanners: unterminated and nested constructs, line-start markers.
private let nastyCorpus: [String] = [
    "", " ", "\n", "\r\n", "\t\t", "   \n  \n", "\r", "\n\n\n", "\u{FEFF}", "\u{0}",
    "let x = 1", "let s = \"unterminated\nnext line", "'unterminated single", "/* open comment", "// only comment",
    "# only comment", "-- sql comment", "<!-- html open", "<div", "<div class=\"", "</", "<",
    "\"\"\"", "\"\"\"abc", "'''", "'''abc\n", "```", "`", "'", "\"", "\\", "\\\"", "\"\\", "\\\\", "\\\\line",
    "$", "${", "${unterminated", "$(", "$((", "$(shell", "$$", "$$${", "@", "@x.y.", "@\"", "@'", "@\"\nhere", "#", "#include",
    "#{", "#[", "#[Attr", "\"#{", "\"#{a\n", "\"${", "\"$(", "`${", "\"\\(", "\"\\(a",
    "=begin", "=begin\nx", "=begin\n=end", "=end", "<<EOF", "<<EOF\nbody", "<<-EOF\n\tEOF", "<<~EOS\n x\nEOS", "<<<EOT\nx\nEOT;",
    "<<<'EOT'", "<<", "<<<", "<<<<", "1 << 2", "x <<EOF > f\nx\nEOF\ny",
    "<?php", "<?", "?>", "<?=", "<? php",
    "--[[", "--[==[", "--[=[ x ]]", "[[", "[=[", "[==", "]]", "x[[1]]", "--[", "--[=",
    "{-", "{-# pragma", "{- {- -}", "-}", "-->", "--|", "a --> b -- c",
    "''", "'''", "''${", "'''${x}'''", "''\\", "'' x ''${y}",
    "~r/", "~r/x", "~w(", "~S\"\"\"\nx", "~", "~~~", "~Z", ":ok", ":\"", ":", "::", "a::b", "x ? y : z", "key: v", "key:",
    "%w[", "%w[a b", "%(", "%q{", "x %w", "a % b", "5 %% 2", "%in%", "%a b%", "%",
    "<-", "<<-", "->", "->>", "|>", "x<-5", "a -> b",
    "-Param", "-", "- -", "[string]", "[int[]]$x", "$a[0]", "[", "[a", "Get-Item", "get-item -Path x", "Foo-Bar",
    "[section", "[section]", "[[table]]", "[[a", "[a]b]", "key = ", "key =", "= v", "a.b.\"c d\" = 1", "{ a = ", "[[[[", "]]]]", "}}}}",
    "d = 1979-05-27 07:3", "x = +", "x = -inf", "x = +nan", "1979-05-27", "07:32:00", "0x", "1e", "1e+", "1.", "1..2", ".5",
    "FROM", "FROM a AS", "RUN \\", "RUN \\\n", "ONBUILD", "onbuild onbuild", "ENV A=", "# c\n\\\n",
    ".PHONY:", "all:", ":", "a: b: c", "a := ", "a ::= b", "a :::= b", "\t", "\t@", "\t$(", "$(", "${", "$@", "$", "$$",
    "ifeq (", "else else else", "override override override", "define", "export", "FOO = $(BAR",
    "@media", "@media (", "a {", "a { b", "a { b:", "a { b: c", "}", "}}", "{{", ";", ";;", "a;{", "url(", "url(x", "url(\"",
    "#fff", "#ff", "#ffff;", "1.5e", "1e3px", "--", "--x", "--x:", "-", "+", ".", "#{", "#{$a", "@{", "@{a", "$a: ", "&:",
    "// c\n/* d", "a { /* ", "a { // ", "b { c: url(//x) } // y", "a\n  b: c\n d", "a\n\tb\n", "\n  \n a",
    "# H", "#H", "####### x", "# ", "> q", ">>>", "- ", "-", "1.", "1) x", "* * *", "***", "---", "- - -", "___", "***a",
    "```", "```\n", "```x", "```x`", "~~~", "~~~~\n~~~", "````\n```\n", "``` a\nb\n```` ", "`", "``", "```a```", "`a``b```c",
    "[", "[]", "[a]", "[a](", "[a](b", "[a][", "[a][b", "[a]:", "[a]: b", "![", "![a](b)", "<", "<a", "<a>", "<http", "<http://x",
    "<!--", "<!-- x", "<!-- x -->", "a <!-- x\ny --> z", "\\", "\\`", "\\\u{1F600}",
    "diff", "diff --git", "@@", "@@ -1 +1 @@", "---", "+++", "---\n+++", "--- a\n+++ b\n@@\n--- c\n+++ d", "+", "-", "\\ No newline",
    "+a\r\n-b\r\n c\r\n", "index 1..2", "Binary files a and b differ",
    "日本語 = \"テキスト\" // コメント", "émoji 🙂 = '😀' # 🎉", "naïve_café = 1", "a\u{0301}b = 2", "🙂", "a🙂", "🙂=\"🙂\"",
    "\"🙂", "'🙂", "# 🙂", "/* 🙂", "<!-- 🙂", "$🙂", "@🙂", ":🙂", "~🙂", "[🙂", "[🙂](🙂)", "`🙂`", "\\🙂", "=🙂",
    "tabs\tand\r\nCRLF\r\n# c\r\nx = 1\r\n", "func f() -> Int { return 1 }\n", "def f():\n\treturn f'{x!r}'\n",
    "SELECT * FROM t WHERE a = 'x''y' -- c\n;", "<a href='x' b=\"y\" c>text &amp; more</a><br/><?xml version=\"1.0\"?>",
    "if [ -z \"$a\" ]; then echo \"${b:-c}\"; fi # x\n", "fn f<'a>(x: &'a str) { let c = 'x'; }",
    "val s = s\"a ${m(\"k\")} $x\"\n", "'a' 'sym 'a'b", "'\\n' '\\u{1F600}' '\\", "'é' 'é",
    String(repeating: "a", count: 10_000), String(repeating: "\"", count: 101), String(repeating: "/*", count: 51),
    String(repeating: "<", count: 51), String(repeating: "'\\", count: 51), String(repeating: "\u{1F600}", count: 200),
    String(repeating: "`", count: 70), String(repeating: "[", count: 70), String(repeating: "$(", count: 70),
    String(repeating: "{-", count: 70), String(repeating: "--[", count: 70), String(repeating: "#{", count: 70),
    String((0..<512).map { Character(UnicodeScalar(UInt8($0 % 256))) }),
]

private let fuzzFragments = [
    "\"", "'", "`", "\"\"\"", "'''", "//", "/*", "*/", "#", "--", "<!--", "-->", "<", ">", "</", "/>", "=", "\\", "\n",
    "\r\n", " ", "\t", "$", "${", "$(", "#{", "}", "{", "(", ")", "[", "]", ":", ": ", "- ", "@", "#!", "r#\"", "0x", "1.5",
    "e+", "12", "true", "null", "func", "let", "SELECT", "if", "fi", "Foo", "bar_baz", "é", "日本", "🙂", "\u{0301}", "&",
    "|", ";", ",", ".", "...", "~", "!", "?", "%", "^", "=begin", "=end", "<<EOF", "EOF", "<<~", "<<<", "<?php", "?>",
    "--[[", "]]", "[=[", "]=]", "{-", "-}", "{-#", "#-}", "''", "~r/", "~w(", "%w[", "<#", "#>", "@\"", "\"@", "-Param",
    "$env:", "Get-", "[int]", "::", "->", "<-", "%in%", "|>", ":ok", "key:", "FROM ", "RUN ", "\\\n", "$@", "$^", "all:",
    ".PHONY", "define", "endef", "ifeq", "endif", "@media", "url(", "#fff", "10px", "!important", "&:hover", "```", "~~~",
    "# ", "> ", "[a](", ")", "<http://", "+++ ", "--- ", "@@ ", "diff ", "+x\n", "-x\n", "\\\\", "[sec]", "[[t]]",
]

@Suite("CodeTokenizer – shared nasty corpus")
struct CodeTokenizerCorpusTests {
    @Test("tokens reproduce the input for every language on the nasty corpus", arguments: allLanguages)
    func corpusRoundTrip(_ language: String) {
        for sample in nastyCorpus {
            let tokens = CodeTokenizer.tokenize(sample, language: language)
            #expect(codeJoined(tokens) == sample, "language \(language), sample \(sample.debugDescription)")
            for (index, token) in tokens.enumerated() {
                #expect(!token.text.isEmpty, "empty token: \(language), \(sample.debugDescription)")
                if index > 0 {
                    #expect(!(token.kind == .plain && tokens[index - 1].kind == .plain),
                            "adjacent plain tokens: \(language), \(sample.debugDescription)")
                }
            }
        }
    }

    @Test("every alias round-trips like its canonical language", arguments: CodeTokenizerAliasTests.cases)
    func aliasRoundTrip(_ entry: CodeTokenizerAliasTests.AliasCase) {
        for sample in nastyCorpus.prefix(120) {
            #expect(codeTokens(sample, entry.alias) == codeTokens(sample, entry.canonical))
        }
    }

    @Test("random fragment soup round-trips for every language", arguments: allLanguages)
    func fuzzRoundTrip(_ language: String) {
        var rng = SplitMix64(seed: 0xFEED_FACE ^ UInt64(truncatingIfNeeded: language.utf8.reduce(5381) { ($0 &* 33) &+ Int($1) }))
        for _ in 0..<250 {
            let count = Int(rng.next() % 80)
            var s = ""
            for _ in 0..<count { s += fuzzFragments[Int(rng.next() % UInt64(fuzzFragments.count))] }
            let tokens = CodeTokenizer.tokenize(s, language: language)
            #expect(codeJoined(tokens) == s, "language \(language), input \(s.debugDescription)")
        }
    }

    @Test("every token boundary is a character boundary (non-ASCII text survives)", arguments: allLanguages)
    func multibyteBoundaries(_ language: String) {
        let pieces = ["é", "日本語", "🙂", "a\u{0301}"]
        for piece in pieces {
            let templates = [
                "\"%\"", "'%'", "# %", "// %", "/* % */", "<!-- % -->", "% = %", "<a b=\"%\">%</a>", "$%", "@%", ":%", "`%`",
                "[%](%)", "-%", "--%", "{-%-}", "%:", "[%]", "%\n%",
            ]
            for template in templates {
                let sample = template.replacingOccurrences(of: "%", with: piece)
                #expect(codeJoined(CodeTokenizer.tokenize(sample, language: language)) == sample,
                        "language \(language), sample \(sample.debugDescription)")
            }
        }
    }
}
