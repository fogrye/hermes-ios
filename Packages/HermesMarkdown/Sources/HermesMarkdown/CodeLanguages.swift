import Foundation

/// Declarative description of a language for `CodeLexer`.
struct LanguageSpec: Sendable {
    /// Selects the scanner. `generic` is the C-like loop driven by the flags below; every other family adds
    /// language-specific scanning (see the `CodeLexer+…` files).
    enum Family: Sendable {
        case generic, json, yaml, markup, bash, python, rust, sql
        case ruby, php, lua, rLang, elixir, haskell, zig, nix, powershell
        case toml, ini, dockerfile, makefile, css, markdown, diff
    }

    enum HeredocStyle: Sendable { case shell, ruby, php }

    enum CSSDialect: Sendable { case css, scss, sass, less }

    /// `\(…)` (Swift), `${…}` (JS, Kotlin, Dart, Scala, Nix), `#{…}` (Ruby, Elixir), `$(…)` (PowerShell) inside
    /// the listed quote kinds: the balanced group is skipped so nested quotes do not end the string.
    struct Interpolation: Sendable {
        var marker: UInt8
        var open: UInt8
        var close: UInt8
        var quotes: [UInt8]
    }

    var family: Family = .generic
    var keywords: Set<String> = []
    var types: Set<String> = []
    var caseInsensitive = false
    var lineComments: [[UInt8]] = []
    var blockComment: (open: [UInt8], close: [UInt8])?
    var nestedBlockComments = false
    /// String delimiters (`"`, `'`, `` ` ``).
    var quotes: [UInt8] = []
    /// Delimiters whose strings may span lines.
    var multilineQuotes: [UInt8] = []
    var tripleQuotes = false
    /// Lowercased string prefixes (`f`, `rb`, …) recognised right before a quote.
    var stringPrefixes: Set<String> = []
    /// Capitalised identifiers containing a lowercase letter are types.
    var capitalizedTypes = false
    /// `@name` is an attribute/decorator/annotation.
    var atAttributes = false
    /// `#name` is a preprocessor directive / compiler directive.
    var hashDirectives = false
    var dollarIdentifiers = false
    /// `$name`, `${name}` are variables (`.type`).
    var shellVariables = false
    /// `$scope:name` variables (PowerShell).
    var scopedVariables = false
    /// `#` only starts a comment at a word boundary (shell-like languages).
    var wordBoundaryComments = false
    /// Backslash escapes inside single quotes (fish).
    var singleQuoteEscapes = false
    /// `''` inside `'…'` (and `""` inside `"…"`) is an escaped quote.
    var doubledQuotes = false
    var interpolation: Interpolation?
    var heredoc: HeredocStyle?
    /// `'x'` is a character literal; `'name` is reported as `lifetimeKind` (or left plain when `nil`).
    var charLiterals = false
    var lifetimeKind: CodeToken.Kind?
    /// `.`, `-` and `'` are identifier characters (R, Nix, Haskell).
    var identDots = false
    var identDash = false
    var identPrime = false
    var cssDialect: CSSDialect = .css
}

/// Language ids, aliases and their lexer specs.
public enum CodeLanguages {
    /// Stable lowercase id of `language` (e.g. `"javascript"`, `"cpp"`, `"shell"`, `"dockerfile"`), or `nil` when the
    /// language is not supported. Case-insensitive; a `language-` prefix is ignored.
    public static func canonicalName(for language: String?) -> String? {
        id(for: language)?.rawValue
    }

    /// Canonical ids of every supported language, sorted.
    public static var supportedLanguageNames: [String] {
        ID.allCases.map(\.rawValue).sorted()
    }

    /// Every spelling that resolves to `canonicalName`, canonical id included, sorted. Empty for unknown ids.
    public static func aliases(for canonicalName: String) -> [String] {
        guard let target = ID(rawValue: canonicalName) else { return [] }
        return aliasMap.filter { $0.value == target }.map(\.key).sorted()
    }

    static func spec(for language: String?) -> LanguageSpec? {
        guard let id = id(for: language) else { return nil }
        return spec(for: id)
    }

    private static func id(for language: String?) -> ID? {
        guard var name = language?.lowercased().trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        if name.hasPrefix("language-") { name = String(name.dropFirst("language-".count)) }
        return aliasMap[name]
    }

    enum ID: String, CaseIterable, Sendable {
        case swift, python, javascript, typescript, json, shell, fish, powershell, go, rust, yaml, toml, ini
        case html, xml, sql, c, cpp, objc, java, kotlin, csharp, ruby, php, dockerfile, makefile
        case css, scss, sass, less, markdown, diff, graphql, lua, r, dart, scala, elixir, haskell, zig, nix, protobuf
    }

    private static let aliasTable: [(ID, [String])] = [
        (.swift, []),
        (.python, ["py", "python3", "py3"]),
        (.javascript, ["js", "jsx", "mjs", "cjs", "node"]),
        (.typescript, ["ts", "tsx", "mts", "cts"]),
        (.json, ["jsonc", "json5", "jsonl"]),
        (.shell, ["bash", "sh", "zsh", "shellscript", "console"]),
        (.fish, []),
        (.powershell, ["ps1", "pwsh", "psm1", "psd1", "posh"]),
        (.go, ["golang"]),
        (.rust, ["rs"]),
        (.yaml, ["yml"]),
        (.toml, []),
        (.ini, ["conf", "cfg", "properties", "editorconfig", "desktop", "env", "dotenv", "gitconfig"]),
        (.html, ["xhtml", "htm"]),
        (.xml, ["svg", "plist", "xsd", "xsl", "xslt"]),
        (.sql, ["postgres", "postgresql", "mysql", "sqlite", "psql"]),
        (.c, ["h"]),
        (.cpp, ["c++", "cc", "cxx", "hpp", "hh"]),
        (.objc, ["objective-c", "objectivec", "m", "mm"]),
        (.java, []),
        (.kotlin, ["kt", "kts"]),
        (.csharp, ["c#", "cs"]),
        (.ruby, ["rb", "rake", "gemspec"]),
        (.php, ["phtml"]),
        (.dockerfile, ["docker", "containerfile"]),
        (.makefile, ["make", "mk", "mak", "gnumakefile"]),
        (.css, []),
        (.scss, []),
        (.sass, []),
        (.less, []),
        (.markdown, ["md", "mdx", "mkd"]),
        (.diff, ["patch", "udiff"]),
        (.graphql, ["gql", "graphqls"]),
        (.lua, []),
        (.r, ["rscript"]),
        (.dart, []),
        (.scala, ["sc", "sbt"]),
        (.elixir, ["ex", "exs"]),
        (.haskell, ["hs"]),
        (.zig, []),
        (.nix, []),
        (.protobuf, ["proto", "proto2", "proto3"]),
    ]

    private static let aliasMap: [String: ID] = {
        var map: [String: ID] = [:]
        for (id, names) in aliasTable {
            map[id.rawValue] = id
            for name in names { map[name] = id }
        }
        return map
    }()

    private static func spec(for id: ID) -> LanguageSpec {
        switch id {
        case .swift: swift
        case .python: python
        case .javascript, .typescript: javascript
        case .json: json
        case .shell: bash
        case .fish: fish
        case .powershell: powershell
        case .go: go
        case .rust: rust
        case .yaml: yaml
        case .toml: toml
        case .ini: ini
        case .html, .xml: markup
        case .sql: sql
        case .c: c
        case .cpp: cpp
        case .objc: objc
        case .java: java
        case .kotlin: kotlin
        case .csharp: csharp
        case .ruby: ruby
        case .php: php
        case .dockerfile: dockerfile
        case .makefile: makefile
        case .css: css
        case .scss: scss
        case .sass: sass
        case .less: less
        case .markdown: markdown
        case .diff: diff
        case .graphql: graphql
        case .lua: lua
        case .r: rLanguage
        case .dart: dart
        case .scala: scala
        case .elixir: elixir
        case .haskell: haskell
        case .zig: zig
        case .nix: nix
        case .protobuf: protobuf
        }
    }

    static func words(_ s: String) -> Set<String> {
        Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }

    static func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
}
