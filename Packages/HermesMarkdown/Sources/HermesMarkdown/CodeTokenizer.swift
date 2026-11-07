import Foundation

/// One highlighted run of source code. Concatenating all tokens of `CodeTokenizer.tokenize`
/// reproduces the input exactly.
public struct CodeToken: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case keyword, string, comment, number, type, plain
        /// Diff output only (`diff` / `patch`): an added line, a removed line, and hunk/file header lines.
        case inserted, deleted, meta
    }

    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public typealias CodeTokenKind = CodeToken.Kind

/// Lightweight, regex-free syntax highlighter. It is a single forward pass over the UTF-8 bytes (linear
/// time, no backtracking on unterminated strings or comments), never drops, reorders or splits characters,
/// and degrades to one `.plain` token for unknown languages.
///
/// Supported languages (canonical id; see `CodeLanguages.supportedLanguageNames` and
/// `CodeLanguages.aliases(for:)` for the aliases, matching is case-insensitive and ignores a `language-` prefix):
/// - Compiled: swift, c, cpp, objc, java, kotlin, csharp, go, rust, dart, scala, zig, protobuf.
/// - Scripting: python, javascript, typescript, ruby, php, lua, r, elixir, haskell, nix, graphql.
/// - Shell: shell (bash/sh/zsh), fish, powershell, dockerfile, makefile.
/// - Data and markup: json, yaml, toml, ini, html, xml, css, scss, sass, less, markdown, sql.
/// - diff (patch, udiff): line-level `.inserted` / `.deleted` / `.meta` tokens that exclude the newline;
///   see `DiffParser` for the same classification as plain values.
///
/// JSON/YAML/TOML/INI keys, CSS properties, Makefile targets and shell/PHP/PowerShell variables are reported
/// as `.type`; Ruby/Elixir symbols and atoms as `.string`.
public enum CodeTokenizer {
    public static func tokenize(_ code: String, language: String?) -> [CodeToken] {
        if code.isEmpty { return [] }
        guard let spec = CodeLanguages.spec(for: language) else {
            return [CodeToken(kind: .plain, text: code)]
        }
        var lexer = CodeLexer(spec: spec, bytes: Array(code.utf8))
        lexer.run()
        return lexer.tokens
    }
}
