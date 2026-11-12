import Foundation
import HermesCore
import HermesMarkdown
import SwiftUI

/// A text file ready to draw: Markdown as blocks, source as highlighted chunks of lines, anything else as plain chunks.
/// Built off the main actor (tokenizing half a megabyte is not main-thread work) and drawn lazily, chunk by chunk.
nonisolated struct FileDocument: Sendable {
    enum Body: Sendable {
        case markdown([IndexedBlock])
        /// Highlighted source: horizontal scrolling, line numbers.
        case code(language: String, lines: HighlightedLines)
        /// Prose, logs, data: wrapped, no numbers.
        case plain(HighlightedLines)
    }

    struct IndexedBlock: Identifiable, Sendable {
        let id: Int
        let block: MarkdownBlock
    }

    var body: Body
    /// The Markdown source, for "Show Source" and Copy.
    var text: String
    var isTruncated: Bool
    var byteSize: Int64

    /// A name for the language, as `CodeTokenizer` knows it, for a file name (`nil`: no highlighting).
    static func language(forFileName name: String) -> String? {
        switch name.lowercased() {
        case "dockerfile": return "dockerfile"
        case "makefile", "gnumakefile": return "makefile"
        case "gemfile", "rakefile", "podfile", "gemspec", "podspec": return "ruby"
        case "cmakelists.txt": return nil
        default: break
        }
        let ext = FilePaths.extension(of: name)
        guard !ext.isEmpty else { return nil }
        switch ext {
        case "plist", "storyboard", "xib", "entitlements", "xcconfig", "pbxproj": return ext == "xcconfig" ? "ini" : "xml"
        case "jsonc", "json5", "ipynb": return "json"
        case "conf", "cfg", "properties": return "ini"
        case "mjs", "cjs", "jsx": return "javascript"
        case "tsx": return "typescript"
        case "vue", "svelte", "astro", "xhtml": return "html"
        default: return CodeLanguages.canonicalName(for: ext)
        }
    }

    /// Reads `text` for the file called `name`. `asSource` shows Markdown as source instead of rendered.
    static func make(name: String, kind: FileKind, text: String, isTruncated: Bool, byteSize: Int64, asSource: Bool = false) -> Self {
        let body: Body
        if kind == .markdown, !asSource {
            body = .markdown(MarkdownParser.parse(text).enumerated().map { IndexedBlock(id: $0.offset, block: $0.element) })
        } else if let language = (kind == .markdown ? "markdown" : language(forFileName: name)),
                  kind == .code || kind == .markdown {
            body = .code(language: language, lines: HighlightedLines.make(text, language: language))
        } else if kind == .code || DelimitedText.declaredDelimiter(name: name) != nil {
            // A table's rows are not wrapped: one line per row, scrolling sideways, as source.
            body = .code(language: "text", lines: HighlightedLines.make(text, language: nil))
        } else {
            body = .plain(HighlightedLines.make(text, language: nil))
        }
        return Self(body: body, text: text, isTruncated: isTruncated, byteSize: byteSize)
    }
}

/// Source text cut into chunks of consecutive lines, each an attributed string: a lazy stack draws the chunks on screen
/// instead of laying out one text of tens of thousands of lines.
nonisolated struct HighlightedLines: Sendable {
    struct Chunk: Identifiable, Sendable {
        let id: Int
        /// 1-based number of the chunk's first line.
        let firstLine: Int
        let lineCount: Int
        let text: AttributedString

        /// `"1\n2\n3"` for the gutter.
        var numbers: String { (firstLine..<firstLine + lineCount).map(String.init).joined(separator: "\n") }
    }

    let chunks: [Chunk]
    let lineCount: Int
    /// Width of the gutter in digits.
    var digits: Int { String(lineCount).count }

    static let chunkLines = 60
    /// A line longer than this is cut when drawn (a minified bundle is one line of megabytes).
    static let lineLimit = 3_000

    static func make(_ source: String, language: String?, chunkLines: Int = chunkLines) -> Self {
        var text = source
        if text.hasSuffix("\n") { text.removeLast() }
        text = prepared(text)
        var chunks: [Chunk] = []
        var current = AttributedString()
        var lineInChunk = 0
        var firstLine = 1
        var total = 0
        func flush() {
            guard lineInChunk > 0 || !current.characters.isEmpty else { return }
            // Chunks stack with no break between them, so a chunk does not end in one (a trailing newline draws a blank line).
            if current.characters.last == "\n" { current.characters.removeLast() }
            chunks.append(Chunk(id: chunks.count, firstLine: firstLine, lineCount: max(lineInChunk, 1), text: current))
            firstLine += max(lineInChunk, 1)
            current = AttributedString()
            lineInChunk = 0
        }
        for token in CodeTokenizer.tokenize(text, language: language) {
            let color = Self.color(for: token.kind)
            let pieces = token.text.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, piece) in pieces.enumerated() {
                if !piece.isEmpty {
                    var run = AttributedString(String(piece))
                    if let color { run.foregroundColor = color }
                    current.append(run)
                }
                if index < pieces.count - 1 {
                    current.append(AttributedString("\n"))
                    lineInChunk += 1
                    total += 1
                    if lineInChunk == chunkLines { flush() }
                }
            }
        }
        // The text's last line has no break; count it.
        if !current.characters.isEmpty || chunks.isEmpty {
            lineInChunk += 1
            total += 1
            flush()
        }
        return Self(chunks: chunks, lineCount: max(total, 1))
    }

    /// What is drawn of `source`: a blank line becomes a single space (so every line has a height whatever the layout does
    /// with an empty one) and the part of a line past `lineLimit` is cut.
    static func prepared(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            if line.isEmpty { return " " }
            return line.count > lineLimit ? String(line.prefix(lineLimit)) + "… (+\(line.count - lineLimit) characters)" : String(line)
        }.joined(separator: "\n")
    }

    static func color(for kind: CodeToken.Kind) -> Color? {
        switch kind {
        case .keyword: .pink
        case .string: .red
        case .comment: .gray
        case .number: .blue
        case .type: .teal
        case .plain: nil
        case .inserted: .green
        case .deleted: .red
        case .meta: .purple
        }
    }
}
