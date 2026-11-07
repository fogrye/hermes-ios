import HermesMarkdown

/// Shared helpers for the `CodeTokenizer*Tests` files (no tests live here).
func codeTokens(_ code: String, _ language: String) -> [CodeToken] {
    CodeTokenizer.tokenize(code, language: language)
}

func codeTexts(_ kind: CodeToken.Kind, in tokens: [CodeToken]) -> [String] {
    tokens.filter { $0.kind == kind }.map(\.text)
}

func codeJoined(_ tokens: [CodeToken]) -> String { tokens.map(\.text).joined() }
