import SwiftUI

/// A soft fade instead of "…" where a text is cut off at the end of its lines (like Safari's tab titles).
///
/// The text keeps its own `lineLimit`, which decides how big it is: the size, whether `reservesSpace` holds lines back and
/// the truncation are all worked out by `Text` in the layout pass, exactly as before. A `TextRenderer` then draws the
/// result: when `Text.Layout.isTruncated` is false it draws the lines untouched; when it is true it leaves out the
/// ellipsis `Text` appended to the last line and fades the end of that line out. Nothing is measured separately, nothing
/// is state, so the fade is decided in the same pass that lays the text out (no late flip, no second layout, no mask
/// layer for a text that fits). Accessibility is not touched: VoiceOver reads the whole string.
///
/// The fade is at the end of the last visible line (the right in a left-to-right line, the left in a right-to-left one).
/// In a multi-line text the lines above are untouched and the last line, which `Text` fills character by character up to
/// the edge, dissolves at its end: the reader sees the sentence go on and be cut, which a corner fade on a word-wrapped
/// line would not show when the line stopped a word short of the edge.
///
/// A text squeezed into a frame too narrow even for its ellipsis is not reported as truncated by `Text` (which then draws
/// its glyphs past the frame); every line is clipped to its own bounds, and one that overflows them by more than a space
/// fades at the edge it overflows.
///
/// Middle truncation (`View.fadeMiddleTruncation()`, file names and model ids keep their ending) fades too: the ellipsis
/// is left out, the text before the gap fades out where it is cut and the text after it fades in, over the same length.
nonisolated enum FadeTruncation {
    /// How the end of a cut-off line fades.
    nonisolated struct Span: Equatable {
        /// Where the text is still fully opaque.
        var opaqueX: CGFloat
        /// Where it is gone. Less than `opaqueX` when the text runs right to left.
        var clearX: CGFloat

        var length: CGFloat { abs(clearX - opaqueX) }
    }

    /// The shortest and longest fade, in points.
    static let lengthRange: ClosedRange<CGFloat> = 20...48

    /// The fade length for a line `height` points tall: about a line and a half, so it follows Dynamic Type.
    static func length(forLineHeight height: CGFloat) -> CGFloat {
        min(max(height * 1.5, lengthRange.lowerBound), lengthRange.upperBound)
    }

    /// How far glyphs may stick out of their line before it counts as overflowing: more than a trailing space, which
    /// `Text` lays out past the end of a wrapped line.
    static func overflowTolerance(forLineHeight height: CGFloat) -> CGFloat { height * 0.8 }

    /// The fade of a line whose visible text covers `textMinX…textMaxX` and where `Text` put its ellipsis (`ellipsisMidX`).
    /// The text ends where the ellipsis began, so the fade ends exactly there (the last character is gone, no half
    /// letter is left). `nil` when there is nothing to fade (no visible text).
    static func span(textMinX: CGFloat, textMaxX: CGFloat, ellipsisMidX: CGFloat, length: CGFloat) -> Span? {
        let width = textMaxX - textMinX
        guard width > 0, length > 0 else { return nil }
        let fade = min(length, width)
        let endsAtRight = ellipsisMidX >= (textMinX + textMaxX) / 2
        return endsAtRight
            ? Span(opaqueX: textMaxX - fade, clearX: textMaxX)
            : Span(opaqueX: textMinX + fade, clearX: textMinX)
    }

    /// The fade of a line whose glyphs cover `textMinX…textMaxX` but whose frame is only `lineMinX…lineMaxX`: it fades
    /// out at the edge the text sticks out of, the one it sticks out of the most. `nil` when the text overflows by no
    /// more than `tolerance` on either side.
    static func overflowSpan(
        textMinX: CGFloat, textMaxX: CGFloat, lineMinX: CGFloat, lineMaxX: CGFloat, tolerance: CGFloat, length: CGFloat
    ) -> Span? {
        let right = textMaxX - lineMaxX
        let left = lineMinX - textMinX
        guard max(right, left) > tolerance, lineMaxX > lineMinX, length > 0 else { return nil }
        let fade = min(length, lineMaxX - lineMinX)
        return right >= left
            ? Span(opaqueX: lineMaxX - fade, clearX: lineMaxX)
            : Span(opaqueX: lineMinX + fade, clearX: lineMinX)
    }

    /// The fades either side of the gap `Text` cut out of the middle of a line: the left text fades out at its right end, the
    /// right text fades in from its left end, each over `length` or the width of the text, whichever is less. `nil` when
    /// either side has no text.
    static func gapSpans(
        leftMinX: CGFloat, leftMaxX: CGFloat, rightMinX: CGFloat, rightMaxX: CGFloat, length: CGFloat
    ) -> (left: Span, right: Span)? {
        guard leftMaxX > leftMinX, rightMaxX > rightMinX, length > 0 else { return nil }
        let leftFade = min(length, leftMaxX - leftMinX)
        let rightFade = min(length, rightMaxX - rightMinX)
        return (
            Span(opaqueX: leftMaxX - leftFade, clearX: leftMaxX),
            Span(opaqueX: rightMinX + rightFade, clearX: rightMinX)
        )
    }

    /// The position of the ellipsis `Text` put into the middle of a line, from each run's lowest and highest character
    /// index (`nil` for a run without characters). The ellipsis takes the index where the text was cut, and the text after
    /// it continues further on, so it is the last run before a jump in the indices. `nil` when the indices have no jump
    /// (the line is not cut in the middle).
    static func positionOfMiddleEllipsis(in ranges: [(min: Int, max: Int)?]) -> Int? {
        let ordered = ranges.enumerated().compactMap { position, range in range.map { (position, $0) } }
            .sorted { $0.1.min < $1.1.min }
        for (before, after) in zip(ordered, ordered.dropFirst()) where after.1.min > before.1.max + 1 {
            return before.0
        }
        return nil
    }

    /// The position of the greatest element of `keys`, skipping `nil`s; `nil` when none is left. The ellipsis `Text`
    /// appends to a cut-off line is the run with the greatest character index in every direction of text (in a
    /// right-to-left line it stands at the left, so "the last run" would be the first word), which is how it is told from
    /// the text.
    static func positionOfGreatest<Key: Comparable>(in keys: [Key?]) -> Int? {
        var best: (position: Int, key: Key)?
        for (position, key) in keys.enumerated() {
            guard let key else { continue }
            if let current = best, key <= current.key { continue }
            best = (position, key)
        }
        return best?.position
    }

    /// How much of the text is kept at `t` (0 at the opaque end of the fade, 1 where it is gone): a smoothstep, so the fade
    /// has no visible beginning or end.
    static func keep(at t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0), 1)
        return 1 - clamped * clamped * (3 - 2 * clamped)
    }

    /// Gradient stops, from the opaque end to the cleared end, of the layer that erases (`destinationOut`): what is kept
    /// is erased by 0, what is gone by 1.
    static func eraseStops(steps: Int = 6) -> [Gradient.Stop] {
        (0...steps).map { index in
            let t = CGFloat(index) / CGFloat(steps)
            return Gradient.Stop(color: .black.opacity(1 - keep(at: t)), location: t)
        }
    }
}

/// Draws a `Text` and replaces its ellipsis with a fade. Use `View.fadeTruncation()`. `nonisolated`: SwiftUI draws text on
/// its render thread (iOS 26 renders off the main thread), where a main-actor closure here traps in `dispatch_assert_queue`.
nonisolated struct FadeTruncationRenderer: TextRenderer {
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let lastIndex = layout.count - 1
        for (index, line) in layout.enumerated() {
            if layout.isTruncated && index == lastIndex {
                drawCutOff(line, in: &ctx)
            } else {
                drawWhole(line, in: &ctx)
            }
        }
    }

    /// A line `Text` did not cut: drawn as it is, clipped to its own frame (a text squeezed into a frame narrower than its
    /// ellipsis is not reported as truncated, and its glyphs would run into the neighbours), and faded where it sticks out
    /// of that frame by more than a space.
    private func drawWhole(_ line: Text.Layout.Line, in ctx: inout GraphicsContext) {
        let frame = line.typographicBounds.rect
        let height = frame.height
        let clip = Path(frame.insetBy(dx: -2, dy: -height * 0.3))
        var text: CGRect?
        for run in line {
            let rect = run.typographicBounds.rect
            text = text.map { $0.union(rect) } ?? rect
        }
        guard let text, let span = FadeTruncation.overflowSpan(
            textMinX: text.minX, textMaxX: text.maxX, lineMinX: frame.minX, lineMaxX: frame.maxX,
            tolerance: FadeTruncation.overflowTolerance(forLineHeight: height),
            length: FadeTruncation.length(forLineHeight: height)
        ) else {
            var clipped = ctx
            clipped.clip(to: clip)
            clipped.draw(line)
            return
        }
        fade(Array(line), by: span, in: text.union(frame), clip: clip, ctx: &ctx)
    }

    /// The last line of a text `Text` cut off: its ellipsis is left out and the end of the text fades out where it was.
    private func drawCutOff(_ line: Text.Layout.Line, in ctx: inout GraphicsContext) {
        let runs = Array(line)
        let base = runs.compactMap { $0.characterIndices.min() }.min()
        if let base, let gap = FadeTruncation.positionOfMiddleEllipsis(
            in: runs.map { run in
                guard let low = run.characterIndices.min(), let high = run.characterIndices.max() else { return nil }
                return (base.distance(to: low), base.distance(to: high))
            }
        ) {
            drawMiddleCut(runs, ellipsis: gap, line: line, in: &ctx)
            return
        }
        guard let position = FadeTruncation.positionOfGreatest(in: runs.map { $0.characterIndices.max() }) else {
            drawWhole(line, in: &ctx)
            return
        }
        let ellipsis = runs[position]
        let visible = runs.enumerated().filter { $0.offset != position }.map(\.element)
        guard let first = visible.first else { return }
        let text = visible.dropFirst().reduce(first.typographicBounds.rect) { $0.union($1.typographicBounds.rect) }
        let height = line.typographicBounds.rect.height
        guard let span = FadeTruncation.span(
            textMinX: text.minX, textMaxX: text.maxX, ellipsisMidX: ellipsis.typographicBounds.rect.midX,
            length: FadeTruncation.length(forLineHeight: height)
        ) else {
            for run in visible { ctx.draw(run) }
            return
        }
        fade(visible, by: span, in: text, clip: nil, ctx: &ctx)
    }

    /// A line `Text` cut in the middle: the ellipsis is left out, the text before the gap fades out where it is cut and the
    /// text after it fades in.
    private func drawMiddleCut(_ runs: [Text.Layout.Run], ellipsis position: Int, line: Text.Layout.Line, in ctx: inout GraphicsContext) {
        let mid = runs[position].typographicBounds.rect.midX
        let visible = runs.enumerated().filter { $0.offset != position }.map(\.element)
        let left = visible.filter { $0.typographicBounds.rect.midX < mid }
        let right = visible.filter { $0.typographicBounds.rect.midX >= mid }
        func bounds(_ group: [Text.Layout.Run]) -> CGRect? {
            group.dropFirst().reduce(group.first?.typographicBounds.rect) { $0?.union($1.typographicBounds.rect) }
        }
        guard let leftBounds = bounds(left), let rightBounds = bounds(right), let spans = FadeTruncation.gapSpans(
            leftMinX: leftBounds.minX, leftMaxX: leftBounds.maxX, rightMinX: rightBounds.minX, rightMaxX: rightBounds.maxX,
            length: FadeTruncation.length(forLineHeight: line.typographicBounds.rect.height)
        ) else {
            for run in visible { ctx.draw(run) }
            return
        }
        fade(left, by: spans.left, in: leftBounds, clip: nil, ctx: &ctx)
        fade(right, by: spans.right, in: rightBounds, clip: nil, ctx: &ctx)
    }

    /// `runs` with the end of the text erased along `span`.
    private func fade(_ runs: [Text.Layout.Run], by span: FadeTruncation.Span, in area: CGRect, clip: Path?, ctx: inout GraphicsContext) {
        let margin = area.height
        ctx.drawLayer { layer in
            if let clip { layer.clip(to: clip) }
            for run in runs { layer.draw(run) }
            layer.blendMode = .destinationOut
            layer.fill(
                Path(area.insetBy(dx: -margin, dy: -margin)),
                with: .linearGradient(
                    Gradient(stops: FadeTruncation.eraseStops()),
                    startPoint: CGPoint(x: span.opaqueX, y: 0), endPoint: CGPoint(x: span.clearX, y: 0)
                )
            )
        }
    }
}

extension View {
    /// Fades the end of a text that is cut off by its `lineLimit` instead of ending it in "…". The text must be a plain
    /// `Text` (with any styling modifiers) below this modifier; give it its `lineLimit` as before.
    func fadeTruncation() -> some View {
        textRenderer(FadeTruncationRenderer())
    }

    /// `.fadeMiddleTruncation()` that fades both sides of the gap instead of showing "…": the start fades out where it is
    /// cut and the end fades in after the gap.
    func fadeMiddleTruncation() -> some View {
        truncationMode(.middle).fadeTruncation()
    }
}
