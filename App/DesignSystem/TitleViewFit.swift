import SwiftUI
import UIKit

extension View {
    /// Puts the hosted title view of this screen (the `.principal` toolbar item) back at the size its slot in the bar gives it
    /// when it has been left at its ideal size.
    ///
    /// SwiftUI hosts a `.principal` item as the navigation item's `titleView`, a view whose frame the bar's own slot decides
    /// (the space between the back button and the buttons on the right, narrower than a long title). A back swipe that is let
    /// go before it completes makes UIKit put that view back into the bar *sized to its ideal width*, and the slot, which
    /// did not change, never lays it out again: the title is a whole line wide, drawn under the buttons, with no fade where
    /// the bar cuts it off and its status line pushed out of the screen (iOS 27.2). The screen reappears (`viewDidAppear`) after
    /// such a swipe, which is when the frame is put right; a title that is as wide as its slot is left alone.
    func fitsTitleView() -> some View {
        background { TitleViewFitter().frame(width: 0, height: 0).allowsHitTesting(false) }
    }
}

nonisolated enum TitleViewFit {
    /// How much wider than its slot a title view may be before it counts as left at its ideal size (a pixel of rounding).
    static let tolerance: CGFloat = 0.5

    /// The frame a title view must have inside its slot: the slot itself when the view is wider than it, `nil` when the
    /// view is fine as it is (narrower than the slot or as wide as it) or the slot is not laid out yet.
    static func corrected(_ frame: CGRect, in slot: CGRect) -> CGRect? {
        guard slot.width > 0, slot.height > 0, frame.width > slot.width + tolerance else { return nil }
        return slot
    }
}

private struct TitleViewFitter: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> TitleViewFitController { TitleViewFitController() }
    func updateUIViewController(_ controller: TitleViewFitController, context: Context) {}
}

/// A child of the screen's hosting controller; its appearance callbacks are the screen's.
final class TitleViewFitController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let titleView = parent?.navigationItem.titleView, let slot = titleView.superview else { return }
        if let frame = TitleViewFit.corrected(titleView.frame, in: slot.bounds) { titleView.frame = frame }
    }
}
