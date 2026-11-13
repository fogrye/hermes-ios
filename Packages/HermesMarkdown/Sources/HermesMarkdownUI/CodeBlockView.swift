import HermesMarkdown
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A fenced/indented code block: header bar (language label + Copy), horizontally scrolling
/// monospaced highlighted text. An html or svg block is not shown as code but as a canvas card with its live page
/// (`CanvasCard`), the source behind its "…" menu. Equatable so streaming appends never re-render finished blocks.
public struct CodeBlockView: View, Equatable {
    private let code: String
    private let language: String?
    private let style: MarkdownStyle
    private let isTail: Bool

    @Environment(\.markdownIsStreaming) private var isStreaming
    @State private var copied = false
    @State private var copyGeneration = 0

    /// - Parameter isTail: the block is the last of the text, so while the text still streams its fence may be open:
    ///   an html or svg block then shows a stand-in until the text settles. Other blocks ignore it.
    public init(code: String, language: String?, style: MarkdownStyle = .message, isTail: Bool = false) {
        self.code = code
        self.language = language
        self.style = style
        self.isTail = isTail
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.code == rhs.code && lhs.language == rhs.language && lhs.style == rhs.style && lhs.isTail == rhs.isTail
    }

    public var body: some View {
        if let kind = previewKind {
            CanvasCard(source: code, kind: kind, style: style, isWriting: isOpenTail)
        } else {
            VStack(spacing: 0) {
                header
                Divider().opacity(0.6)
                bodyContent
            }
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var previewKind: HTMLSandbox.Kind? {
        HTMLSandbox.isPreviewable(language: language, source: code) ? HTMLSandbox.kind(forLanguage: language) : nil
    }

    /// The block is the last of a reply that is still streaming, so its fence may still be open.
    private var isOpenTail: Bool { isTail && isStreaming }

    private var isDiff: Bool { CodeLanguages.canonicalName(for: language) == "diff" }

    @ViewBuilder
    private var bodyContent: some View {
        if isDiff {
            FadingHorizontalScroll(fillsWidth: true) { DiffBodyView(code: code, style: style) }
        } else {
            FadingHorizontalScroll { codeText }
        }
    }

    /// Highlighted code in a single non-wrapping text; `body` only adds horizontal scrolling.
    /// An `Equatable` child: toggling the Copy feedback never re-tokenises the code.
    var codeText: some View {
        HighlightedCodeText(code: code, language: language, style: style).equatable()
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(language ?? "text")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: copy) {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                    Text(copied ? "Copied" : "Copy")
                        .contentTransition(.interpolate)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(copied ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 6)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copied ? "Copied" : "Copy code")
            .task(id: copyGeneration) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                withAnimation(.snappy) { copied = false }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
    }

    private func copy() {
        Self.copyToPasteboard(code)
        withAnimation(.snappy) { copied = true }
        copyGeneration += 1
    }

    static func copyToPasteboard(_ string: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = string
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #endif
    }

    // MARK: Highlighting

    /// Highlighting is skipped above this size to keep streaming of huge blocks cheap.
    static let highlightLimit = 40_000

    static func highlight(_ code: String, language: String?) -> AttributedString {
        guard code.utf8.count <= highlightLimit else { return AttributedString(code) }
        var result = AttributedString()
        for token in CodeTokenizer.tokenize(code, language: language) {
            var piece = AttributedString(token.text)
            if let color = Self.color(for: token.kind) { piece.foregroundColor = color }
            result.append(piece)
        }
        return result
    }

    /// Semantic system colors adapt to light/dark automatically; `nil` keeps the inherited text color.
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

/// The monospaced, highlighted code text. Equatable on its inputs, so SwiftUI skips `body`
/// (and the tokenizer) unless the code, language or style actually change.
struct HighlightedCodeText: View, Equatable {
    let code: String
    let language: String?
    let style: MarkdownStyle

    var body: some View {
        Text(CodeBlockView.highlight(code, language: language))
            .font(style.codeFont)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }
}
