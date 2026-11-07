import Foundation
import HermesMarkdown
import SwiftUI

/// Marks the run that stands for a formula (`$x^2$`): the run's own text is the plain-text rendering, shown until the
/// typeset picture is available (and read by VoiceOver).
enum InlineMathAttribute: AttributedStringKey {
    typealias Value = MathSpan
    static let name = "hermesInlineMath"
}

/// Converts the inline Markdown of one block into an `AttributedString`.
enum InlineRenderer {
    static func render(_ source: String, codeFont: Font, files: MarkdownFileLinks? = nil) -> AttributedString {
        // Formulas are taken out first: Markdown would read `\(`, `_` and `*` inside them.
        let (prepared, formulas) = InlineMath.substitutingPlaceholders(in: source)
        var result: AttributedString
        do {
            result = try AttributedString(
                markdown: prepared,
                options: AttributedString.MarkdownParsingOptions(
                    allowsExtendedAttributes: false,
                    interpretedSyntax: .inlineOnlyPreservingWhitespace,
                    failurePolicy: .returnPartiallyParsedIfPossible
                )
            )
        } catch {
            result = AttributedString(prepared)
        }

        var codeRanges: [Range<AttributedString.Index>] = []
        var unsafeLinks: [Range<AttributedString.Index>] = []
        for run in result.runs {
            if let url = run.link, !isAllowedLink(url) { unsafeLinks.append(run.range) }
        }
        for range in unsafeLinks { result[range].link = nil }

        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            codeRanges.append(run.range)
        }
        for range in codeRanges {
            result[range].font = codeFont
            result[range].backgroundColor = Color.primary.opacity(0.1)
            // A span that is one file path opens that file: tinted like a link, tagged for the hit areas.
            if let files, result[range].link == nil,
               let target = files.resolve(String(result[range].characters)) {
                result[range][InlineFileAttribute.self] = target
                result[range].foregroundColor = .accentColor
            }
        }
        if source.contains("http") { linkify(&result) }
        if !formulas.isEmpty { putFormulas(formulas, into: &result) }
        return result
    }

    /// Replaces each placeholder scalar by the formula's plain-text rendering, tagged with the formula.
    private static func putFormulas(_ formulas: [MathSpan], into result: inout AttributedString) {
        var offsets: [(offset: Int, formula: MathSpan)] = []
        var offset = 0
        for character in result.characters {
            if let scalar = character.unicodeScalars.first, let n = InlineMath.spanIndex(of: scalar), n < formulas.count {
                offsets.append((offset, formulas[n]))
            }
            offset += 1
        }
        // From the end, so the offsets of the ones before stay valid.
        for (offset, formula) in offsets.reversed() {
            let lower = result.index(result.startIndex, offsetByCharacters: offset)
            let upper = result.index(lower, offsetByCharacters: 1)
            var piece = AttributedString(TeXPlainText.convert(formula.source))
            if let attributes = result[lower..<upper].runs.first?.attributes { piece.mergeAttributes(attributes) }
            piece[InlineMathAttribute.self] = formula
            result.replaceSubrange(lower..<upper, with: piece)
        }
    }

    /// Plain text (no Markdown) with its bare `http(s)://…` URLs turned into links: what a user typed stays verbatim.
    static func linkified(plain source: String) -> AttributedString {
        var result = AttributedString(source)
        if source.contains("http") { linkify(&result) }
        return result
    }

    /// Model output is untrusted: only web and mail links stay tappable (no `tel:`, `sms:`,
    /// custom app schemes, `javascript:` …).
    static func isAllowedLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https" || scheme == "mailto"
    }

    /// Turns bare `http(s)://…` URLs in plain (non-link, non-code) runs into links.
    static func linkify(_ attributed: inout AttributedString) {
        var edits: [(Range<AttributedString.Index>, URL)] = []
        for run in attributed.runs {
            if run.link != nil { continue }
            if run.inlinePresentationIntent?.contains(.code) == true { continue }
            let text = String(attributed[run.range].characters)
            guard text.contains("http") else { continue }
            for match in urlMatches(in: text) {
                let lower = attributed.index(run.range.lowerBound, offsetByCharacters: match.offset)
                let upper = attributed.index(lower, offsetByCharacters: match.length)
                edits.append((lower..<upper, match.url))
            }
        }
        for (range, url) in edits { attributed[range].link = url }
    }

    struct URLMatch {
        var offset: Int
        var length: Int
        var url: URL
    }

    static func urlMatches(in text: String) -> [URLMatch] {
        var matches: [URLMatch] = []
        var searchFrom = text.startIndex
        while searchFrom < text.endIndex,
              let found = text.range(of: "http", range: searchFrom..<text.endIndex) {
            let tail = text[found.lowerBound...]
            guard tail.hasPrefix("http://") || tail.hasPrefix("https://") else {
                searchFrom = found.upperBound
                continue
            }
            // Must not be glued to a preceding word character.
            if found.lowerBound > text.startIndex {
                let prev = text[text.index(before: found.lowerBound)]
                if prev.isLetter || prev.isNumber {
                    searchFrom = found.upperBound
                    continue
                }
            }
            var end = found.lowerBound
            while end < text.endIndex, !text[end].isWhitespace, !"<>\"".contains(text[end]) {
                end = text.index(after: end)
            }
            var candidate = text[found.lowerBound..<end]
            // Trailing punctuation is prose, not part of the URL; an unmatched `)` likewise.
            while let last = candidate.last {
                if ".,;:!?'*]".contains(last) {
                    candidate = candidate.dropLast()
                } else if last == ")", candidate.filter({ $0 == "(" }).count < candidate.filter({ $0 == ")" }).count {
                    candidate = candidate.dropLast()
                } else {
                    break
                }
            }
            if candidate.count > "https://".count,
               let url = URL(string: String(candidate)), url.host() != nil {
                matches.append(URLMatch(
                    offset: text.distance(from: text.startIndex, to: found.lowerBound),
                    length: candidate.count,
                    url: url
                ))
            }
            searchFrom = candidate.endIndex > found.lowerBound ? candidate.endIndex : found.upperBound
        }
        return matches
    }
}
