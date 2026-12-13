import Foundation

/// Reply text → speakable text: port of Desktop's `speech-text.ts` (`sanitizeTextForSpeech`, `cutSentences`).
public enum SpeechText {
    // MARK: Patterns (verbatim from the Desktop source; `\w`, `\d` and `\b` are spelled ASCII-only like JavaScript)

    static let emoji = pattern(
        #"(?:[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}]|[\x{FE0F}\x{200D}]|[\x{E0020}-\x{E007F}])+"#
    )
    static let fencedCode = pattern(#"```[\s\S]*?(?:```|\z)"#)
    static let inlineCode = pattern(#"`([^`]+)`"#)
    static let markdownLink = pattern(#"\[([^\]]+)\]\(([^)]+)\)"#)
    static let paragraphBreak = pattern(#"[ \t]*\n{2,}[ \t]*"#)
    static let punctuatedParagraphBreak = pattern(#"([.!?])([*_~`>"'’”)}\]]*)[ \t]*\n{2,}[ \t]*"#)
    static let softBreak = pattern(#"[ \t]*\n[ \t]*"#)
    /// A file-link token ("MEDIA:/path/to/report.xlsx") is silence; a sentence-final period/comma after it is kept.
    static let mediaPath = pattern(#"[ \t]*MEDIA:\S+?(?=[.,;:!?)\]]*(?:\s|\z))"#)
    static let lineFinalColon = pattern(#":\s*$"#, options: .anchorsMatchLines)
    static let thinkingPrefix = pattern(
        #"^\s*(?:\([^)\n]{1,48}\)\s*)?"#
            + #"(?:processing|thinking|reasoning|analyzing|pondering|contemplating|musing|cogitating|ruminating|"#
            + #"deliberating|mulling|reflecting|computing|synthesizing|formulating|brainstorming)\.\.\.\s*"#,
        options: .caseInsensitive
    )
    static let url = pattern(#"(?<![A-Za-z0-9_])https?://\S+"#, options: .caseInsensitive)
    static let hyphenatedLineBreak = pattern(#"(\p{L})-\n(\p{L})"#)
    static let heading = pattern(#"^#{1,6}\s+"#, options: .anchorsMatchLines)
    static let markers = pattern(#"[*_~>#]"#)
    static let listBullet = pattern(#"^\s*[-+*]\s+"#, options: .anchorsMatchLines)
    static let trailingColon = pattern(#":\s*\z"#)
    static let whitespace = pattern(#"\s+"#)
    static let sentenceCut = pattern(#"[.!?…。！？]+["'”’)\]]*\s+"#)

    /// The patterns are literals of this file: one that fails to compile is a programming error.
    static func pattern(_ source: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: source, options: options)
        } catch {
            preconditionFailure("invalid pattern \(source): \(error)")
        }
    }

    static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: template
        )
    }

    // MARK: Sanitizing

    public static func sanitize(_ text: String) -> String {
        // Tables first: their right-align marker is a trailing colon, and closing colons earlier would mangle it.
        let withoutTables = summarizeMarkdownTables(text)
        // Close line-final colons BEFORE newlines are flattened so "the regex list:" before a code block closes.
        let pre = replacing(lineFinalColon, in: withoutTables, with: ".")
        var cleaned = normalizeLineBreaks(pre)
        cleaned = replacing(fencedCode, in: cleaned, with: "")
        cleaned = replacing(thinkingPrefix, in: cleaned, with: " ")
        cleaned = replacing(markdownLink, in: cleaned, with: "$1")
        cleaned = replacing(inlineCode, in: cleaned, with: "$1")
        cleaned = replacing(url, in: cleaned, with: "")
        cleaned = replacing(mediaPath, in: cleaned, with: "")
        cleaned = replacing(emoji, in: cleaned, with: " ")
        var spoken = pruneIdentifierTokens(cleaned)
        spoken = replacing(heading, in: spoken, with: "")
        spoken = replacing(markers, in: spoken, with: "")
        spoken = replacing(listBullet, in: spoken, with: "")
        spoken = replacing(trailingColon, in: spoken, with: ".")
        spoken = replacing(whitespace, in: spoken, with: " ")
        return spoken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeLineBreaks(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        result = replacing(hyphenatedLineBreak, in: result, with: "$1$2")
        result = replacing(punctuatedParagraphBreak, in: result, with: "$1$2 ")
        result = replacing(paragraphBreak, in: result, with: ". ")
        return replacing(softBreak, in: result, with: " ")
    }

    // MARK: Sentence cutting

    /// Emits complete sentences as they form and holds the incomplete tail; `flush` drains everything.
    /// Too-short fragments ("e.g. ", "1. ") stay buffered unless a later boundary extends them.
    public static func cutSentences(
        _ buffer: String,
        flush: Bool,
        minSentenceChars: Int? = nil,
        tuning: VoiceTuning = .standard
    ) -> (sentences: [String], rest: String) {
        let minChars = minSentenceChars ?? tuning.minSentenceCharacters
        let text = buffer as NSString
        var sentences = [String]()
        var start = 0
        for match in sentenceCut.matches(in: buffer, range: NSRange(location: 0, length: text.length)) {
            let end = match.range.location + match.range.length
            let candidate = text.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.utf16.count >= minChars {
                sentences.append(candidate)
                start = end
            }
        }
        var rest = text.substring(from: start)
        if flush {
            let tail = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { sentences.append(tail) }
            rest = ""
        }
        return (sentences, rest)
    }
}

/// Incremental wrapper over `SpeechText.cutSentences`: a pure accumulator over the reply text.
public struct IncrementalSpeechSentenceBuffer: Sendable {
    private var buffer = ""
    private let tuning: VoiceTuning

    public init(tuning: VoiceTuning = .standard) {
        self.tuning = tuning
    }

    /// Complete sentences, raw (not sanitized).
    public mutating func append(_ text: String) -> [String] {
        let cut = SpeechText.cutSentences(buffer + text, flush: false, tuning: tuning)
        buffer = cut.rest
        return cut.sentences
    }

    /// The rest at end of reply.
    public mutating func flush() -> [String] {
        let cut = SpeechText.cutSentences(buffer, flush: true, tuning: tuning)
        buffer = ""
        return cut.sentences
    }
}
