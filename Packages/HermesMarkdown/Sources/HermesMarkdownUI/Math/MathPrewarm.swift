import Foundation
import HermesMarkdown

/// Starts drawing the formulas of a text as soon as it is parsed, which is before its rows exist: by the time a row is
/// laid out the picture is usually in memory, or at least its box is known.
enum MathPrewarm {
    /// At most this many formulas of one text are started (the rest are drawn when their row asks).
    static let maxSpans = 64

    /// Formulas in `blocks`, in reading order. A display block that is still being typed (`includeDisplayBlocks: false`)
    /// is left to its own view, which waits for the source to settle.
    static func spans(in blocks: [MarkdownBlock], includeDisplayBlocks: Bool) -> [MathSpan] {
        var found: [MathSpan] = []
        collect(blocks, includeDisplayBlocks: includeDisplayBlocks, into: &found)
        return found
    }

    nonisolated static func schedule(markdown: String, blocks: [MarkdownBlock], includeDisplayBlocks: Bool) {
        guard InlineMath.mightContainMath(markdown) else { return }
        let spans = spans(in: blocks, includeDisplayBlocks: includeDisplayBlocks)
        guard !spans.isEmpty else { return }
        Task { @MainActor in MathRenderer.shared.prewarm(spans) }
    }

    private static func collect(_ blocks: [MarkdownBlock], includeDisplayBlocks: Bool, into found: inout [MathSpan]) {
        for block in blocks where found.count < maxSpans {
            switch block {
            case .heading(_, let text), .paragraph(let text):
                collect(inline: text, into: &found)
            case .codeBlock(let language, let code):
                if includeDisplayBlocks, language == "math", !code.isEmpty {
                    found.append(MathSpan(source: code.trimmingCharacters(in: .whitespacesAndNewlines), display: true))
                }
            case .quote(let inner):
                collect(inner, includeDisplayBlocks: includeDisplayBlocks, into: &found)
            case .list(let list):
                for item in list.items { collect(item.blocks, includeDisplayBlocks: includeDisplayBlocks, into: &found) }
            case .table(let table):
                for cell in table.header + table.rows.flatMap({ $0 }) { collect(inline: cell, into: &found) }
            case .thematicBreak, .directive:
                break
            }
        }
    }

    private static func collect(inline text: String, into found: inout [MathSpan]) {
        guard InlineMath.mightContainMath(text) else { return }
        for case .math(let span) in InlineMath.segments(in: text) where found.count < maxSpans { found.append(span) }
    }
}
