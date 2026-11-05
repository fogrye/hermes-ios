import Testing
import HermesMarkdown

private func tok(_ kind: CodeToken.Kind, _ text: String) -> CodeToken { CodeToken(kind: kind, text: text) }

private func tokens(_ code: String, _ language: String) -> [CodeToken] {
    CodeTokenizer.tokenize(code, language: language)
}

private func texts(_ kind: CodeToken.Kind, in tokens: [CodeToken]) -> [String] {
    tokens.filter { $0.kind == kind }.map(\.text)
}

private func joined(_ tokens: [CodeToken]) -> String { tokens.map(\.text).joined() }

@Suite("CodeTokenizer – classification")
struct CodeTokenizerClassificationTests {
    @Test("swift")
    func swift() {
        let t = tokens("""
        @MainActor struct User: Codable {
            let name: String // trailing
            var age = 42
            /* block */
            func greet() -> String { "hi \\(name)" }
        }
        """, "swift")
        #expect(texts(.keyword, in: t).contains("@MainActor"))
        #expect(texts(.keyword, in: t).contains("struct"))
        #expect(texts(.keyword, in: t).contains("let"))
        #expect(texts(.keyword, in: t).contains("func"))
        #expect(texts(.type, in: t).contains("User"))
        #expect(texts(.type, in: t).contains("Codable"))
        #expect(texts(.type, in: t).contains("String"))
        #expect(texts(.comment, in: t) == ["// trailing", "/* block */"])
        #expect(texts(.number, in: t) == ["42"])
        #expect(texts(.string, in: t) == ["\"hi \\(name)\""])
    }

    @Test("swift multi-line string literal and escaped quote")
    func swiftStrings() {
        let t = tokens("let a = \"\"\"\nline \"one\"\n\"\"\"\nlet b = \"q\\\"q\"", "swift")
        #expect(texts(.string, in: t) == ["\"\"\"\nline \"one\"\n\"\"\"", "\"q\\\"q\""])
    }

    @Test("python")
    func python() {
        let t = tokens("""
        @dataclass
        class Point(Base):
            \"\"\"Docstring
            spans lines.\"\"\"
            x: int = 0x1F  # comment
            def f(self): return f"{self.x}" + r'\\d' + 'it\\'s'
        """, "python")
        #expect(texts(.keyword, in: t).contains("@dataclass"))
        #expect(texts(.keyword, in: t).contains("class"))
        #expect(texts(.keyword, in: t).contains("def"))
        #expect(texts(.keyword, in: t).contains("return"))
        #expect(texts(.type, in: t).contains("Point"))
        #expect(texts(.type, in: t).contains("int"))
        #expect(texts(.comment, in: t) == ["# comment"])
        #expect(texts(.number, in: t) == ["0x1F"])
        #expect(texts(.string, in: t) == [
            "\"\"\"Docstring\n    spans lines.\"\"\"", "f\"{self.x}\"", "r'\\d'", "'it\\'s'",
        ])
    }

    @Test("javascript / typescript")
    func javascript() {
        let t = tokens("""
        const x: number = 1.5e-3; // note
        export async function load(url) { return await fetch(`${url}/a\\n`) }
        interface Props { name: string }
        """, "ts")
        #expect(texts(.keyword, in: t).contains("const"))
        #expect(texts(.keyword, in: t).contains("export"))
        #expect(texts(.keyword, in: t).contains("async"))
        #expect(texts(.keyword, in: t).contains("await"))
        #expect(texts(.keyword, in: t).contains("interface"))
        #expect(texts(.type, in: t).contains("number"))
        #expect(texts(.type, in: t).contains("Props"))
        #expect(texts(.number, in: t) == ["1.5e-3"])
        #expect(texts(.comment, in: t) == ["// note"])
        #expect(texts(.string, in: t) == ["`${url}/a\\n`"])
    }

    @Test("json keys, values, literals")
    func json() {
        let t = tokens("{\"name\": \"hermes\", \"n\": -12.5, \"ok\": true, \"none\": null, \"list\": [1, 2]}", "json")
        #expect(texts(.type, in: t) == ["\"name\"", "\"n\"", "\"ok\"", "\"none\"", "\"list\""])
        #expect(texts(.string, in: t) == ["\"hermes\""])
        #expect(texts(.keyword, in: t) == ["true", "null"])
        #expect(texts(.number, in: t) == ["12.5", "1", "2"])
    }

    @Test("bash")
    func bash() {
        let t = tokens("""
        #!/bin/sh
        # comment
        if [ -f "$HOME/.rc" ]; then echo 'single $x' ${VAR} $1; fi # tail
        FOO=$HOME && ls -la | grep 42 # not-a-keyword
        echo a#b
        """, "bash")
        #expect(texts(.comment, in: t) == ["#!/bin/sh", "# comment", "# tail", "# not-a-keyword"])
        #expect(texts(.keyword, in: t).contains("if"))
        #expect(texts(.keyword, in: t).contains("then"))
        #expect(texts(.keyword, in: t).contains("fi"))
        #expect(texts(.keyword, in: t).contains("echo"))
        #expect(texts(.type, in: t).contains("${VAR}"))
        #expect(texts(.type, in: t).contains("$1"))
        #expect(texts(.type, in: t).contains("$HOME"))
        #expect(texts(.string, in: t).contains("'single $x'"))
        #expect(texts(.number, in: t).contains("42"))
        // `#` inside a word is not a comment.
        #expect(!texts(.comment, in: t).contains("#b"))
    }

    @Test("go")
    func go() {
        let t = tokens("package main\nfunc (s *Server) Run() error { return nil } // done\nvar r = `raw\nstring`\nx := 'a'", "go")
        #expect(texts(.keyword, in: t).contains("package"))
        #expect(texts(.keyword, in: t).contains("func"))
        #expect(texts(.keyword, in: t).contains("nil"))
        #expect(texts(.type, in: t).contains("Server"))
        #expect(texts(.type, in: t).contains("error"))
        #expect(texts(.string, in: t) == ["`raw\nstring`", "'a'"])
        #expect(texts(.comment, in: t) == ["// done"])
    }

    @Test("rust: lifetimes, chars, raw strings, attributes")
    func rust() {
        let t = tokens("""
        fn longest<'a>(x: &'a str) -> &'a str { let c = 'x'; let n = '\\n'; let r = r#"a "q" b"#; x }
        let v: Vec<u8> = Vec::new(); // c
        """, "rust")
        #expect(texts(.keyword, in: t).contains("fn"))
        #expect(texts(.keyword, in: t).contains("let"))
        #expect(texts(.type, in: t).contains("'a"))
        #expect(texts(.type, in: t).contains("str"))
        #expect(texts(.type, in: t).contains("Vec"))
        #expect(texts(.type, in: t).contains("u8"))
        #expect(texts(.string, in: t) == ["'x'", "'\\n'", "r#\"a \"q\" b\"#"])
        #expect(texts(.comment, in: t) == ["// c"])
    }

    @Test("yaml keys, values, comments, anchors")
    func yaml() {
        let t = tokens("""
        # top comment
        name: hermes   # inline
        "quoted key": 'single'
        items:
          - id: 1
            enabled: true
            ref: *anchor
          - plain string
        url: http://x.y:8080/path
        """, "yaml")
        #expect(texts(.comment, in: t) == ["# top comment", "# inline"])
        #expect(texts(.type, in: t).contains("name"))
        #expect(texts(.type, in: t).contains("\"quoted key\""))
        #expect(texts(.type, in: t).contains("items"))
        #expect(texts(.type, in: t).contains("id"))
        #expect(texts(.type, in: t).contains("enabled"))
        #expect(texts(.type, in: t).contains("*anchor"))
        #expect(texts(.keyword, in: t).contains("true"))
        #expect(texts(.string, in: t).contains("'single'"))
        #expect(texts(.number, in: t).contains("1"))
        // `url:` is a key; the colon inside the value is not.
        #expect(texts(.type, in: t).contains("url"))
        #expect(!texts(.type, in: t).contains("http"))
    }

    @Test("html / xml")
    func markup() {
        let t = tokens("<!DOCTYPE html>\n<!-- note -->\n<div class=\"a b\" id='x' hidden>Hi &amp; <b>there</b><br/></div>", "html")
        #expect(texts(.comment, in: t) == ["<!-- note -->"])
        #expect(texts(.keyword, in: t).contains("<div"))
        #expect(texts(.keyword, in: t).contains("</div"))
        #expect(texts(.keyword, in: t).contains("<br"))
        #expect(texts(.keyword, in: t).contains("/>"))
        #expect(texts(.type, in: t).contains("class"))
        #expect(texts(.type, in: t).contains("hidden"))
        #expect(texts(.string, in: t) == ["\"a b\"", "'x'"])
        // Text content between tags stays plain.
        #expect(t.contains(tok(.plain, "Hi &amp; ")))
        #expect(t.contains(tok(.plain, "there")))
    }

    @Test("an unterminated attribute quote stops at the end of the tag instead of swallowing the document")
    func markupUnterminatedQuote() {
        let t = tokens("<p don't>text isn't colored</p>\n<a title=\"open\n<b>bold</b>", "html")
        #expect(texts(.string, in: t) == ["'t", "\"open"])
        #expect(texts(.keyword, in: t).contains("<b"))
        #expect(texts(.keyword, in: t).contains("</b"))
        #expect(t.contains(tok(.plain, "text isn't colored")))
        #expect(t.contains(tok(.plain, "bold")))
        // Known limitation of the lightweight lexer: a `>` inside a quoted value ends the tag.
        #expect(texts(.string, in: tokens("<a title=\"x > y\">", "html")) == ["\"x "])
    }

    @Test("sql is case-insensitive and treats -- as a comment")
    func sql() {
        let t = tokens("SELECT id, Name FROM users WHERE age >= 21 AND note = 'it''s' -- adults\nlimit 10;", "sql")
        #expect(texts(.keyword, in: t) == ["SELECT", "FROM", "WHERE", "AND", "limit"])
        #expect(texts(.string, in: t) == ["'it''s'"])
        #expect(texts(.comment, in: t) == ["-- adults"])
        #expect(texts(.number, in: t) == ["21", "10"])
        #expect(texts(.type, in: tokens("create table t (a INT, b varchar(10))", "sql")) == ["INT", "varchar"])
    }

    @Test("c")
    func cLanguage() {
        let t = tokens("""
        #include <stdio.h>
        // line
        int main(void) { /* block */ char *s = "x\\n"; return 0xFF; }
        """, "c")
        #expect(texts(.keyword, in: t) == ["#include", "return"])
        #expect(texts(.type, in: t) == ["int", "void", "char"])
        #expect(texts(.comment, in: t) == ["// line", "/* block */"])
        #expect(texts(.string, in: t) == ["\"x\\n\""])
        #expect(texts(.number, in: t) == ["0xFF"])
    }

    @Test("keywords of other C-family languages are not colored in C")
    func cHasNoForeignKeywords() {
        let words = "value get set from let lock class public extends namespace var fun val where async await record"
        #expect(texts(.keyword, in: tokens(words, "c")).isEmpty)
        #expect(texts(.type, in: tokens(words, "c")).isEmpty)
    }

    @Test("each C-family language has its own keyword set")
    func cFamilyKeywordSets() {
        func keywords(_ source: String, _ language: String) -> [String] { texts(.keyword, in: tokens(source, language)) }
        #expect(keywords("template typename namespace nullptr virtual", "cpp")
            == ["template", "typename", "namespace", "nullptr", "virtual"])
        #expect(keywords("template namespace", "java").isEmpty)
        #expect(keywords("public class Foo extends Bar implements Baz { @Override void run() {} }", "java")
            == ["public", "class", "extends", "implements", "@Override"])
        #expect(keywords("fun main() { val x = 1; var y = x }", "kotlin") == ["fun", "val", "var"])
        #expect(keywords("fun val", "csharp").isEmpty)
        #expect(keywords("namespace A { public async Task<int> F() { var x = await G(); lock (x) {} } }", "csharp")
            == ["namespace", "public", "async", "var", "await", "lock"])
        #expect(keywords("lock value", "java").isEmpty)
        #expect(keywords("@interface Foo : NSObject @end\nself.x = nil; BOOL b = YES;", "objc")
            == ["@interface", "@end", "self", "nil", "YES"])
        #expect(texts(.type, in: tokens("public class Foo { String s; }", "java")) == ["Foo", "String"])
        #expect(texts(.keyword, in: tokens("#region R\nint x;", "csharp")) == ["#region"])
        #expect(texts(.string, in: tokens("val s = \"\"\"raw \"quoted\" text\"\"\"", "kotlin")) == ["\"\"\"raw \"quoted\" text\"\"\""])
    }

    @Test("unterminated strings and comments consume to the end of their extent")
    func unterminated() {
        #expect(tokens("let a = \"abc\nlet b = 1", "swift").contains(tok(.string, "\"abc")))
        #expect(texts(.number, in: tokens("let a = \"abc\nlet b = 1", "swift")) == ["1"])
        #expect(texts(.comment, in: tokens("x /* never closed\nstill", "js")) == ["/* never closed\nstill"])
        #expect(texts(.string, in: tokens("s = '''abc\ndef", "python")) == ["'''abc\ndef"])
    }

    @Test("numbers: ranges, member access and separators are not swallowed")
    func numbers() {
        #expect(texts(.number, in: tokens("for i in 1...3 {}", "swift")) == ["1", "3"])
        #expect(texts(.number, in: tokens("x = 1_000 + 0b1010 + 3.14", "python")) == ["1_000", "0b1010", "3.14"])
        #expect(texts(.number, in: tokens("a2 = b3", "python")).isEmpty)
        #expect(texts(.number, in: tokens("1.5e+10 - 2", "go")) == ["1.5e+10", "2"])
    }

    @Test("unknown, missing and empty languages")
    func unknownLanguage() {
        #expect(CodeTokenizer.tokenize("let x = 1", language: "brainfuck") == [tok(.plain, "let x = 1")])
        #expect(CodeTokenizer.tokenize("let x = 1", language: nil) == [tok(.plain, "let x = 1")])
        #expect(CodeTokenizer.tokenize("let x = 1", language: "") == [tok(.plain, "let x = 1")])
        #expect(CodeTokenizer.tokenize("", language: "swift").isEmpty)
        #expect(CodeTokenizer.tokenize("", language: nil).isEmpty)
        #expect(CodeTokenizer.tokenize("x", language: "math") == [tok(.plain, "x")])
    }

    @Test("language aliases resolve to the same highlighter")
    func aliases() {
        let shell = "if [ -n \"$X\" ]; then echo 1; fi # c"
        let reference = tokens(shell, "bash")
        #expect(reference.contains { $0.kind == .keyword })
        for alias in ["sh", "zsh", "shell", "BASH", "Sh"] {
            #expect(tokens(shell, alias) == reference, "alias \(alias)")
        }

        let js = "const a = async () => await x; // c"
        for alias in ["js", "jsx", "ts", "tsx", "typescript", "javascript"] {
            #expect(tokens(js, alias) == tokens(js, "javascript"), "alias \(alias)")
        }

        let py = "def f(x): return None # c"
        #expect(tokens(py, "py") == tokens(py, "python"))
        #expect(tokens(py, "python").contains { $0.kind == .keyword })

        let yml = "key: true # c"
        #expect(tokens(yml, "yml") == tokens(yml, "yaml"))

        let cSource = "int main() { return 0; } // c"
        #expect(tokens(cSource, "h") == tokens(cSource, "c"))
        #expect(tokens(cSource, "c").contains { $0.kind == .keyword })
        for (reference, aliases) in [
            ("cpp", ["c++", "cc", "cxx", "hpp", "hh"]),
            ("objc", ["objective-c", "objectivec", "m", "mm"]),
            ("kotlin", ["kt", "kts"]),
            ("csharp", ["c#", "cs"]),
        ] {
            for alias in aliases {
                #expect(tokens(cSource, alias) == tokens(cSource, reference), "alias \(alias)")
            }
        }

        let markup = "<a href=\"x\">y</a>"
        #expect(tokens(markup, "xml") == tokens(markup, "html"))
        #expect(tokens(markup, "html").contains { $0.kind == .keyword })

        #expect(tokens("select 1", "postgres") == tokens("select 1", "sql"))
        #expect(tokens("fn main() {}", "rs") == tokens("fn main() {}", "rust"))
        #expect(tokens("func main() {}", "golang") == tokens("func main() {}", "go"))
    }

    @Test("adjacent plain tokens are merged and no token is empty")
    func tokenShape() {
        let t = tokens("let   x  =  1  + y", "swift")
        for (i, token) in t.enumerated() {
            #expect(!token.text.isEmpty)
            if i > 0 { #expect(!(token.kind == .plain && t[i - 1].kind == .plain)) }
        }
        #expect(t.first == tok(.keyword, "let"))
    }
}

@Suite("CodeTokenizer – lossless concatenation")
struct CodeTokenizerLosslessTests {
    static let languages = [
        "swift", "python", "py", "js", "jsx", "ts", "tsx", "json", "bash", "sh", "zsh", "go", "rust", "yaml", "yml",
        "html", "xml", "sql", "c", "cpp", "objc", "java", "kotlin", "csharp", "unknown", "math", "",
    ]

    static let samples: [String] = [
        "", " ", "\n", "\r\n", "\t\t", "   \n  \n",
        "let x = 1",
        "let s = \"unterminated\nnext line",
        "'unterminated single",
        "/* open comment",
        "// only comment",
        "# only comment",
        "-- sql comment",
        "<!-- html open",
        "<div",
        "<div class=",
        "<div class=\"",
        "</",
        "<",
        "\"\"\"",
        "\"\"\"abc",
        "'''",
        "```",
        "`",
        "'",
        "\"",
        "\\",
        "\\\"",
        "\"\\",
        "$",
        "${",
        "${unterminated",
        "$$",
        "@",
        "@x.y.",
        "#",
        "#include",
        "r#\"raw",
        "r##\"raw\"#still",
        "'\\u{1F600}'",
        "'a",
        "'é'",
        "0x",
        "1e",
        "1e+",
        "1.",
        "1..2",
        ".5",
        "- - -",
        "key:",
        "key: ",
        "- key: v",
        "- - nested: x",
        "---\n...",
        "? complex key",
        "a: 'it''s'",
        "\"k\": \"v\"",
        "{\"a\": [1, 2, {\"b\": null}], \"c\": \"d\"}",
        "日本語 = \"テキスト\" // コメント",
        "émoji 🙂 = '😀' # 🎉",
        "naïve_café = 1",
        "a\u{0301}b = 2",
        "tabs\tand\r\nCRLF\r\n# c\r\nx = 1\r\n",
        "func f() -> Int { return 1 }\n",
        "def f():\n\treturn f'{x!r}'\n",
        "SELECT * FROM t WHERE a = 'x''y' -- c\n;",
        "<a href='x' b=\"y\" c>text &amp; more</a><br/><?xml version=\"1.0\"?>",
        "if [ -z \"$a\" ]; then echo \"${b:-c}\"; fi # x\n",
        "x := 'a'\ny := `raw\nmulti`\n",
        "fn f<'a>(x: &'a str) { let c = 'x'; }",
        String(repeating: "a", count: 10_000),
        String(repeating: "\"", count: 101),
        String(repeating: "/*", count: 51),
        String(repeating: "<", count: 51),
        String(repeating: "'\\", count: 51),
        String(repeating: "\u{1F600}", count: 200),
        String((0..<512).map { Character(UnicodeScalar(UInt8($0 % 256))) }),
    ]

    @Test("concatenating token texts reproduces the input for every language", arguments: languages)
    func samplesRoundTrip(_ language: String) {
        for sample in Self.samples {
            let tokens = CodeTokenizer.tokenize(sample, language: language)
            #expect(joined(tokens) == sample, "language \(language), sample \(sample.debugDescription)")
            for token in tokens { #expect(!token.text.isEmpty) }
        }
        // `nil` language as well.
        for sample in Self.samples {
            #expect(joined(CodeTokenizer.tokenize(sample, language: nil)) == sample)
        }
    }

    /// Deterministic fuzz: random sequences of syntax-significant fragments.
    @Test("random fragment soup round-trips for every language", arguments: languages)
    func fuzzRoundTrip(_ language: String) {
        let fragments = [
            "\"", "'", "`", "\"\"\"", "'''", "//", "/*", "*/", "#", "--", "<!--", "-->", "<", ">", "</", "/>", "=",
            "\\", "\n", "\r\n", " ", "\t", "$", "${", "}", "{", "(", ")", "[", "]", ":", ": ", "- ", "@", "#!",
            "r#\"", "\"#", "0x", "1.5", "e+", "12", "true", "null", "func", "let", "SELECT", "if", "fi", "Foo",
            "bar_baz", "é", "日本", "🙂", "\u{0301}", "&", "|", ";", ",", ".", "...", "~", "!", "?", "%", "^",
        ]
        var rng = SplitMix64(seed: 0xC0DE_F00D ^ UInt64(truncatingIfNeeded: language.hashValueStable))
        for _ in 0..<150 {
            let count = Int(rng.next() % 60)
            var s = ""
            for _ in 0..<count { s += fragments[Int(rng.next() % UInt64(fragments.count))] }
            let tokens = CodeTokenizer.tokenize(s, language: language)
            #expect(joined(tokens) == s, "language \(language), input \(s.debugDescription)")
        }
    }

    @Test("a long realistic file round-trips and is highlighted")
    func longFile() {
        let source = String(repeating: "func f(_ x: Int) -> String { // c\n    return \"v\\(x)\" + 'q'\n}\n", count: 2_000)
        let tokens = CodeTokenizer.tokenize(source, language: "swift")
        #expect(joined(tokens) == source)
        #expect(tokens.count > 10_000)
    }
}

/// Small deterministic PRNG so fuzz failures are reproducible.
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private extension String {
    /// `hashValue` is randomised per process; derive a stable value from the UTF-8 bytes instead.
    var hashValueStable: Int {
        utf8.reduce(5381) { ($0 &* 33) &+ Int($1) }
    }
}
