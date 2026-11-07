import Testing
import HermesMarkdown

@Suite("CodeLanguages – canonical names and aliases")
struct CodeTokenizerAliasTests {
    /// Every spelling we promise, with the canonical id it must resolve to.
    static let table: [(alias: String, canonical: String)] = [
        ("swift", "swift"),
        ("python", "python"), ("py", "python"), ("python3", "python"), ("py3", "python"),
        ("javascript", "javascript"), ("js", "javascript"), ("jsx", "javascript"), ("mjs", "javascript"),
        ("cjs", "javascript"), ("node", "javascript"),
        ("typescript", "typescript"), ("ts", "typescript"), ("tsx", "typescript"), ("mts", "typescript"),
        ("cts", "typescript"),
        ("json", "json"), ("jsonc", "json"), ("json5", "json"), ("jsonl", "json"),
        ("bash", "shell"), ("sh", "shell"), ("zsh", "shell"), ("shell", "shell"), ("shellscript", "shell"),
        ("console", "shell"),
        ("fish", "fish"),
        ("powershell", "powershell"), ("ps1", "powershell"), ("pwsh", "powershell"),
        ("go", "go"), ("golang", "go"),
        ("rust", "rust"), ("rs", "rust"),
        ("yaml", "yaml"), ("yml", "yaml"),
        ("toml", "toml"),
        ("ini", "ini"), ("conf", "ini"), ("cfg", "ini"), ("properties", "ini"), ("editorconfig", "ini"),
        ("desktop", "ini"),
        ("html", "html"), ("xhtml", "html"), ("htm", "html"),
        ("xml", "xml"), ("svg", "xml"),
        ("sql", "sql"), ("postgres", "sql"), ("postgresql", "sql"), ("mysql", "sql"), ("sqlite", "sql"),
        ("psql", "sql"),
        ("c", "c"), ("h", "c"),
        ("cpp", "cpp"), ("c++", "cpp"), ("cc", "cpp"), ("cxx", "cpp"), ("hpp", "cpp"), ("hh", "cpp"),
        ("objc", "objc"), ("objective-c", "objc"), ("objectivec", "objc"), ("m", "objc"), ("mm", "objc"),
        ("java", "java"),
        ("kotlin", "kotlin"), ("kt", "kotlin"), ("kts", "kotlin"),
        ("csharp", "csharp"), ("c#", "csharp"), ("cs", "csharp"),
        ("ruby", "ruby"), ("rb", "ruby"), ("rake", "ruby"), ("gemspec", "ruby"),
        ("php", "php"),
        ("dockerfile", "dockerfile"), ("docker", "dockerfile"), ("containerfile", "dockerfile"),
        ("makefile", "makefile"), ("make", "makefile"), ("mk", "makefile"), ("mak", "makefile"),
        ("css", "css"), ("scss", "scss"), ("sass", "sass"), ("less", "less"),
        ("markdown", "markdown"), ("md", "markdown"), ("mdx", "markdown"),
        ("diff", "diff"), ("patch", "diff"), ("udiff", "diff"),
        ("graphql", "graphql"), ("gql", "graphql"),
        ("lua", "lua"),
        ("r", "r"),
        ("dart", "dart"),
        ("scala", "scala"), ("sc", "scala"),
        ("elixir", "elixir"), ("ex", "elixir"), ("exs", "elixir"),
        ("haskell", "haskell"), ("hs", "haskell"),
        ("zig", "zig"),
        ("nix", "nix"),
        ("protobuf", "protobuf"), ("proto", "protobuf"), ("proto3", "protobuf"),
    ]

    struct AliasCase: Sendable {
        var alias: String
        var canonical: String
    }

    static let cases = table.map { AliasCase(alias: $0.alias, canonical: $0.canonical) }

    @Test("every alias resolves to its canonical id", arguments: cases)
    func aliasResolves(_ entry: AliasCase) {
        #expect(CodeLanguages.canonicalName(for: entry.alias) == entry.canonical, "\(entry.alias)")
    }

    @Test("matching is case-insensitive, trims spaces and ignores a language- prefix")
    func normalisation() {
        #expect(CodeLanguages.canonicalName(for: "RUBY") == "ruby")
        #expect(CodeLanguages.canonicalName(for: "Rb") == "ruby")
        #expect(CodeLanguages.canonicalName(for: "language-ruby") == "ruby")
        #expect(CodeLanguages.canonicalName(for: "LANGUAGE-PowerShell") == "powershell")
        #expect(CodeLanguages.canonicalName(for: "  zsh ") == "shell")
        #expect(CodeLanguages.canonicalName(for: "C++") == "cpp")
        #expect(CodeLanguages.canonicalName(for: "Dockerfile") == "dockerfile")
    }

    @Test("unknown, empty and nil languages are unsupported and tokenize as one plain token")
    func unknown() {
        for language in ["brainfuck", "", " ", "language-", "math", "text", "plaintext", "rubyx", "c--"] {
            #expect(CodeLanguages.canonicalName(for: language) == nil, "\(language)")
            let t = codeTokens("let x = 1 // y", language)
            #expect(t == [CodeToken(kind: .plain, text: "let x = 1 // y")], "\(language)")
        }
        #expect(CodeLanguages.canonicalName(for: nil) == nil)
        #expect(CodeTokenizer.tokenize("", language: "ruby").isEmpty)
    }

    @Test("supportedLanguageNames is sorted, unique and covers every group")
    func supported() {
        let names = CodeLanguages.supportedLanguageNames
        #expect(names == names.sorted())
        #expect(Set(names).count == names.count)
        for canonical in Set(Self.table.map(\.canonical)) {
            #expect(names.contains(canonical), "\(canonical)")
        }
        #expect(Set(names) == Set(Self.table.map(\.canonical)))
        for name in names {
            #expect(CodeLanguages.canonicalName(for: name) == name)
        }
    }

    @Test("aliases(for:) lists every spelling of a language")
    func aliasList() {
        #expect(CodeLanguages.aliases(for: "ruby") == ["gemspec", "rake", "rb", "ruby"])
        #expect(CodeLanguages.aliases(for: "nope").isEmpty)
        for entry in Self.table {
            #expect(CodeLanguages.aliases(for: entry.canonical).contains(entry.alias), "\(entry.alias)")
        }
    }

    @Test("a language-prefixed alias highlights like the bare alias", arguments: ["rb", "ps1", "gql", "proto3", "mdx"])
    func prefixedHighlighting(_ alias: String) {
        let code = "# c\nx = 1\n"
        #expect(codeTokens(code, "language-" + alias) == codeTokens(code, alias))
    }
}
