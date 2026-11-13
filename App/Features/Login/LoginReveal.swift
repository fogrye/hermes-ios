import CoreGraphics

/// Where the sign-in form's scroll view comes to rest while the keyboard is up on a phone on its side. The part of the
/// window the keyboard leaves is 166 pt on the smallest phone: the field with the keyboard and the control that submits it
/// have to be in that strip together, so the reader sees what to type and where it goes.
nonisolated enum LoginReveal {
    /// Space kept between the strip's edges and what is put into it.
    static let margin: CGFloat = 8

    /// The offset to rest at.
    ///
    /// The field with the keyboard (`focus`), the control above it that gives it context (`leading`: the username over the
    /// password) and the control that submits (`through`) are shown together, centred in `visible`, when they fit. When
    /// the context does not fit it is dropped, and when the field and its button do not fit either, the field goes to the top
    /// of the strip (what follows is a scroll away).
    ///
    /// - Parameters:
    ///   - current: the scroll view's content offset now.
    ///   - visible: the strip the keyboard leaves, in window coordinates.
    ///   - focus: the field's frame, in window coordinates, at `current`.
    ///   - leading: the frame of the control above the field, if it gives context.
    ///   - through: the frame of the control that submits the field, if it is on screen.
    ///   - limits: the offsets the scroll view can rest at.
    static func offset(
        current: CGFloat,
        visible: ClosedRange<CGFloat>,
        focus: CGRect,
        leading: CGRect?,
        through: CGRect?,
        limits: ClosedRange<CGFloat>
    ) -> CGFloat {
        let room = visible.upperBound - visible.lowerBound - 2 * margin
        let bottom = (through ?? focus).maxY
        func fits(from top: CGFloat) -> Bool { bottom - top <= room }

        let top: CGFloat
        if let leading, fits(from: leading.minY) {
            top = leading.minY
        } else if fits(from: focus.minY) {
            top = focus.minY
        } else {
            let delta = focus.minY - (visible.lowerBound + margin)
            return min(max(current + delta, limits.lowerBound), limits.upperBound)
        }
        let delta = (top + bottom) / 2 - (visible.lowerBound + visible.upperBound) / 2
        return min(max(current + delta, limits.lowerBound), limits.upperBound)
    }
}
