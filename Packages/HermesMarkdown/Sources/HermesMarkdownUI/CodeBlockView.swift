import HermesMarkdown
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A fenced/indented code block: header bar (language label + Copy), horizontally scrolling
/// monospaced highlighted text. Equatable so streaming appends never re-render finished blocks.
public struct CodeBlockView: View, Equatable {
    private let code: String
    private let language: String?
    private let style: MarkdownStyle

    @State private var copied = false
    @State private var copyGeneration = 0
    @State private var showsPreview = false
    @State private var expanded = false
    @State private var fullScreen = false
    /// This block's network choice for the preview, once the reader made one (see `HTMLNetworkChoices`).
    @State private var networkChoice: Bool?
    @AppStorage(HTMLNetworkChoices.defaultKey) private var allowsNetworkByDefault = false

    /// `startsInPreview` opens an html or svg block on its Preview instead of its Code; other blocks ignore it.
    public init(code: String, language: String?, style: MarkdownStyle = .message, startsInPreview: Bool = false) {
        self.code = code
        self.language = language
        self.style = style
        _showsPreview = State(initialValue: startsInPreview)
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.code == rhs.code && lhs.language == rhs.language && lhs.style == rhs.style
    }

    public var body: some View {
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
        .onChange(of: code) {
            // A reply that is still streaming changes the block's fingerprint: the choice follows it.
            if let networkChoice { HTMLNetworkChoices().record(networkChoice, forBlock: blockKey) }
        }
    }

    private var previewKind: HTMLSandbox.Kind? {
        HTMLSandbox.isPreviewable(language: language, source: code) ? HTMLSandbox.kind(forLanguage: language) : nil
    }

    private var isDiff: Bool { CodeLanguages.canonicalName(for: language) == "diff" }

    private var blockKey: String { HTMLNetworkChoices.blockKey(language: language, source: code) }

    /// The preview's network switch: this block's remembered choice, else the Settings default (off).
    private var allowsNetwork: Binding<Bool> {
        Binding(
            get: { networkChoice ?? HTMLNetworkChoices().choice(forBlock: blockKey) ?? allowsNetworkByDefault },
            set: { allowed in
                networkChoice = allowed
                HTMLNetworkChoices().record(allowed, forBlock: blockKey)
            }
        )
    }

    @ViewBuilder
    private var bodyContent: some View {
        if showsPreview, let kind = previewKind {
            HTMLPreviewPanel(
                source: code, kind: kind, expanded: $expanded, fullScreen: $fullScreen, allowsNetwork: allowsNetwork
            )
        } else if isDiff {
            FadingHorizontalScroll { DiffBodyView(code: code, style: style) }
        } else {
            FadingHorizontalScroll { codeText }
        }
    }

    /// "Code | Preview" for html and svg blocks.
    private var previewToggle: some View {
        HStack(spacing: 2) {
            toggleButton("Code", selected: !showsPreview) { showsPreview = false }
            toggleButton("Preview", selected: showsPreview) { showsPreview = true }
        }
        .padding(2)
        .background(Color.primary.opacity(0.08), in: Capsule())
    }

    private func toggleButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .frame(minHeight: 24)
                .background(selected ? AnyShapeStyle(.background) : AnyShapeStyle(.clear), in: Capsule())
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
            if previewKind != nil { previewToggle }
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
