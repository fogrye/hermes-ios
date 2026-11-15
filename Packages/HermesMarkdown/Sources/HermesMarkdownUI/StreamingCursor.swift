import SwiftUI

extension EnvironmentValues {
    /// The colour of the blinking block drawn after the last word of the text that ends a streaming reply; `nil` draws none.
    /// Only the paragraph or heading that `endsText` draws it.
    @Entry public var markdownStreamingCursor: Color?
}

/// Draws the text as is, then a block after the last glyph run of the last line. It takes no layout space (it is drawn,
/// not laid out), so the text never re-wraps and nothing changes height when it goes. `phase` 0...1 dims it (the blink).
struct StreamingCursorRenderer: TextRenderer {
    var color: Color
    var phase: Double

    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
        guard let line = layout.last, let run = line.last else { return }
        let height = line.typographicBounds.rect.height * 0.82
        let rect = CGRect(
            x: run.typographicBounds.rect.maxX + 3, y: line.typographicBounds.rect.midY - height / 2,
            width: height * 8 / 18, height: height
        )
        context.opacity = 0.85 - 0.7 * phase
        context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color))
    }
}

/// Puts `StreamingCursorRenderer` on a `Text` when the environment asks for the cursor and this text ends the reply.
struct StreamingCursorModifier: ViewModifier {
    let isActive: Bool

    @Environment(\.markdownStreamingCursor) private var color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    func body(content: Content) -> some View {
        if isActive, let color {
            content
                .textRenderer(StreamingCursorRenderer(color: color, phase: dimmed && !reduceMotion ? 1 : 0))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.55).repeatForever(autoreverses: true), value: dimmed)
                .onAppear { dimmed = true }
        } else {
            content
        }
    }
}
