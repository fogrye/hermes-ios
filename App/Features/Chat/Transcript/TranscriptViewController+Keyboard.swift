import UIKit

/// What the controller knows of one drag, for `ChatKeyboardRule`.
struct TranscriptKeyboardDrag {
    /// A drag is under way (between the finger going down and lifting).
    var active = false
    /// The keyboard was asked to go during this drag: asked once, whatever the finger does afterwards.
    var dismissed = false
    /// How far the finger had gone down the screen at the last scroll tick (the gesture's own translation is gone by the time
    /// the finger lifts and the delegate is told).
    var translation: CGFloat = 0
}

/// Dragging the transcript toward older messages puts the keyboard away after a short way (`ChatKeyboardRule`), instead of
/// only once the finger reaches the keyboard (`keyboardDismissMode = .interactive`, which stays for that case).
///
/// The way is the finger's (the pan gesture's translation), not the content offset: while the finger drags, the layout also
/// moves the offset by itself to keep what the reader sees in place (rows measured above the screen change height, older rows
/// are paged in), and that is no movement of the reader's.
extension TranscriptViewController {
    func keyboardDragBegan() {
        keyboardDrag = TranscriptKeyboardDrag(active: true)
    }

    /// The content moved while the finger is down.
    func keyboardDragMoved() {
        guard collectionView.isDragging, keyboardDrag.active, !keyboardDrag.dismissed else { return }
        keyboardDrag.translation = collectionView.dragTranslation
        guard ChatKeyboardRule.dismissesDuringDrag(movedTowardOlder: keyboardDrag.translation) else { return }
        dismissKeyboard()
    }

    /// The finger lifts: a flick toward older messages that was too quick to cross the distance puts the keyboard away too.
    func keyboardDragEnded(velocity: CGFloat) {
        defer { keyboardDrag = TranscriptKeyboardDrag() }
        guard keyboardDrag.active, !keyboardDrag.dismissed else { return }
        guard ChatKeyboardRule.dismissesOnRelease(movedTowardOlder: keyboardDrag.translation, velocity: velocity) else { return }
        dismissKeyboard()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        keyboardDragEnded(velocity: velocity.y)
    }

    @objc func keyboardFrameChanged(_ note: Notification) {
        // While the finger drags the keyboard down the system moves it itself: only its resting place is of interest.
        guard !collectionView.isDragging, let screen = collectionView.window?.screen else { return }
        let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        keyboardFrameOnScreen = frame.flatMap { $0.minY < screen.bounds.maxY - 1 ? $0 : nil }
    }

    /// Whether the finger is inside the keyboard: the system drags it (interactively) then, and the rule steps aside.
    private var fingerIsInKeyboard: Bool {
        guard let frame = keyboardFrameOnScreen, let window = collectionView.window else { return false }
        let finger = collectionView.panGestureRecognizer.location(in: window)
        return window.convert(frame, from: window.screen.coordinateSpace).contains(finger)
    }

    /// Puts away the keyboard of a text field in the window (the composer): the field resigns, its delegate tells the composer
    /// that focus is gone, and the system animates the keyboard out. A field with a selection keeps it, and the keyboard with it.
    private func dismissKeyboard() {
        guard !fingerIsInKeyboard, let window = collectionView.window, let field = window.firstResponderInput else { return }
        if let range = (field as? UITextInput)?.selectedTextRange, !range.isEmpty { return }
        keyboardDrag.dismissed = true
        field.resignFirstResponder()
    }
}

private extension UIView {
    /// The text input in this view's tree that holds the keyboard.
    var firstResponderInput: UIView? {
        if isFirstResponder, self is UITextInput { return self }
        for subview in subviews {
            if let found = subview.firstResponderInput { return found }
        }
        return nil
    }
}
