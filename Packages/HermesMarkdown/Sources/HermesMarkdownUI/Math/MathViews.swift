import HermesMarkdown
import SwiftUI

extension EnvironmentValues {
    /// The Markdown being drawn is still receiving text: rich renderers wait for it to settle instead of drawing every
    /// intermediate state.
    @Entry var markdownIsStreaming = false
}

/// One formula at a font size: its picture in the exact box that was measured (reserved from the first frame when the
/// formula is known), the plain-text rendering while it is not.
struct FormulaImage: View {
    let span: MathSpan
    let fontSize: CGFloat

    @State private var drawn = 0

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a declaration, not an expression, inside a view builder
        let _ = drawn
        let renderer = MathRenderer.shared
        Group {
            if let metrics = renderer.metrics(for: span) {
                let factor = fontSize / MathRenderer.referenceFontSize
                let image = renderer.image(for: span, fontSize: fontSize)
                ZStack {
                    if let image { image } else { Color.clear }
                }
                .frame(width: metrics.width * factor, height: metrics.height * factor)
            } else {
                Text(TeXPlainText.convert(span.source)).italic().font(.system(size: fontSize))
            }
        }
        .task(id: span.cacheKey) {
            await renderer.ensure(span)
            drawn &+= 1
        }
    }
}

/// `$$ … $$` / `\[ … \]` and ```` ```math ```` blocks: the formula centered in a box that is reserved before it is drawn,
/// horizontally scrollable when wider than the screen, long press for its source.
///
/// While the text is still streaming the source is shown as it arrives and the formula is drawn once the source has
/// stayed unchanged for a moment, so a block does not draw every intermediate state.
struct MathBlockView: View, Equatable {
    let source: String

    @Environment(\.markdownIsStreaming) private var isStreaming
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @State private var drawn = 0

    /// Display formulas are set a little larger than the text.
    private static let displayScale: CGFloat = 1.12
    private static let streamingSettleDelay: Duration = .milliseconds(250)

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source }

    private var span: MathSpan { MathSpan(source: source.trimmingCharacters(in: .whitespacesAndNewlines), display: true) }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a declaration, not an expression, inside a view builder
        let _ = drawn
        let renderer = MathRenderer.shared
        let fontSize = bodySize * Self.displayScale
        let metrics = renderer.metrics(for: span)
        content(renderer: renderer, metrics: metrics, fontSize: fontSize)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .contextMenu {
                Button("Copy LaTeX", systemImage: "doc.on.doc") { CodeBlockView.copyToPasteboard(source) }
                Button("Copy as Text", systemImage: "textformat") {
                    CodeBlockView.copyToPasteboard(TeXPlainText.convert(source))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: TeXPlainText.convert(source)))
            .accessibilityAddTraits(.isImage)
            .task(id: source) {
                if isStreaming { try? await Task.sleep(for: Self.streamingSettleDelay) }
                guard !Task.isCancelled else { return }
                await renderer.ensure(span)
                drawn &+= 1
            }
    }

    @ViewBuilder
    private func content(renderer: MathRenderer, metrics: MathMetrics?, fontSize: CGFloat) -> some View {
        if let metrics, !isStreaming || renderer.image(for: span, fontSize: fontSize) != nil {
            let factor = fontSize / MathRenderer.referenceFontSize
            let size = CGSize(width: metrics.width * factor, height: metrics.height * factor)
            let image = renderer.image(for: span, fontSize: fontSize)
            ViewThatFits(in: .horizontal) {
                picture(image, size: size)
                ScrollView(.horizontal) { picture(image, size: size) }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .scrollIndicators(.hidden)
            }
            .padding(.vertical, 6)
        } else {
            sourcePlaceholder
        }
    }

    private func picture(_ image: Image?, size: CGSize) -> some View {
        ZStack {
            if let image { image } else { Color.clear }
        }
        .frame(width: size.width, height: size.height)
    }

    /// The TeX source in the box the formula will most likely take (the drawn size replaces it in place).
    private var sourcePlaceholder: some View {
        Text(source)
            .font(.system(.footnote, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: Self.estimatedHeight(of: source), alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.vertical, 6)
    }

    /// A guess of the formula's height in points, from its shape (lines, fractions, big operators).
    nonisolated static func estimatedHeight(of source: String) -> CGFloat {
        let lines = max(1, source.split(whereSeparator: \.isNewline).count, source.components(separatedBy: "\\\\").count)
        let tall = ["\\frac", "\\sum", "\\int", "\\prod", "\\sqrt", "\\lim", "\\binom", "\\begin"].contains { source.contains($0) }
        return CGFloat(lines) * (tall ? 44 : 28)
    }
}
