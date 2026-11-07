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

/// Lightweight, regex-free syntax highlighter. It is a single forward pass over the UTF-8 bytes,
/// never drops or reorders characters, and degrades to one `.plain` token for unknown languages.
///
/// Supported (with aliases): swift, python, js/jsx/ts/tsx, json, bash/sh/zsh/shell, go, rust,
/// yaml/yml, html/xml, sql, and the C family (c, cpp, objc, java, kotlin, csharp).
/// JSON/YAML object keys are reported as `.type`.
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
