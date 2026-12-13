import Foundation

/// Identifier-dense tokens (#119207): filenames with extensions, hashes, UUIDs, dense model/version IDs and paths
/// become silence, never a placeholder word. Mirrors `speech/synthesis/text_normalize.py`; extend the shared corpus first.
extension SpeechText {
    private static let filenameExtension = pattern(
        #"[A-Za-z0-9_.-]{0,60}\.(?:wav|ogg|mp3|flac|m4a|aac|py|pyc|ts|tsx|js|jsx|mjs|cjs|json|yaml|yml|toml|md|mdx|txt|"#
            + #"csv|xlsx|xls|pdf|png|jpg|jpeg|gif|webp|svg|log|sql|sh|bash|zsh|rs|go|java|rb|php|html|css|lock|tar|gz|"#
            + #"zip|db|sqlite|sqlite3|onnx|pt|bin|env|ini|conf|cfg|xml)(?![A-Za-z0-9_])"#,
        options: .caseInsensitive
    )
    private static let uuid = pattern(#"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#)
    private static let hashPrefixHex = pattern(
        #"(?<![A-Za-z0-9_])(?:sha(?:-?256|-?512|-?1|3)?|blake2[ab]?|md5|crc32?)[:\s]+[0-9a-fA-F]{7,64}"#,
        options: .caseInsensitive
    )
    private static let hexRun = pattern(#"[0-9a-fA-F]{7,64}"#)
    private static let identifierToken = pattern(#"[A-Za-z0-9_./~@-]+"#)
    private static let dateToken = pattern(#"^[0-9]{4}[-/][0-9]{1,2}(?:[-/][0-9]{1,2})?\z"#)
    private static let pathStart = pattern(#"^(?:~/|\.\.?/|/)"#)
    private static let digit = pattern(#"[0-9]"#)

    private static func found(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isDenseIdentifier(_ token: String) -> Bool {
        if token.contains("@") || found(dateToken, in: token) {
            return false // email addresses, dates
        }
        if found(pathStart, in: token) {
            return true // filesystem paths
        }
        let hasDigit = found(digit, in: token)
        let hasExtension = found(filenameExtension, in: token)
        if token.contains("/") && (hasExtension || hasDigit) {
            return true // paths and dense model IDs
        }
        if hasExtension || found(uuid, in: token) {
            return true
        }
        // Hex-hash runs; digit-free runs ("defaced") are legitimate words and stay.
        if found(hexRun, in: token) && hasDigit {
            return true
        }
        guard hasDigit else { return false }
        let separators = ["_", ".", "/"].filter { token.contains($0) }.count
        let hyphens = token.filter { $0 == "-" }.count
        if separators >= 2 || hyphens >= 2 {
            return true // v2.1.0-beta.3, Llama-3.3-70B, dated filename slugs
        }
        return token.contains("/") || (hyphens >= 1 && separators >= 1)
    }

    static func pruneIdentifierTokens(_ text: String) -> String {
        let withoutHashes = replacing(hashPrefixHex, in: text, with: " ")
        let source = withoutHashes as NSString
        var result = ""
        var cursor = 0
        for match in identifierToken.matches(in: withoutHashes, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let token = source.substring(with: match.range)
            result += isDenseIdentifier(token) ? " " : token
            cursor = match.range.location + match.range.length
        }
        return result + source.substring(from: cursor)
    }
}
