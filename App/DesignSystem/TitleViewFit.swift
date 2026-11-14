import SwiftUI
import UIKit

extension View {
    /// Keeps the hosted title view of this screen (the `.principal` toolbar item) at the size its slot in the bar gives it.
    ///
    /// SwiftUI hosts a `.principal` item as the navigation item's `titleView`, a view whose frame the bar's own slot decides
    /// (the space between the back button and the buttons on the right, narrower than a long title). Two things leave that view
    /// at a size the slot does not have:
    ///
    /// - A back swipe that is let go before it completes makes UIKit put the view back into the bar *sized to its ideal width*,
    ///   and the slot, which did not change, never lays it out again: the title is a whole line wide, drawn under the buttons,
    ///   with no fade where the bar cuts it off and its status line pushed out of the screen (iOS 27.2). The screen reappears
    ///   (`viewDidAppear`) after such a swipe, which is when the frame is put right; a title as wide as its slot is left alone.
    /// - A turned phone: the bar is laid out again at its new width (the title view is centred again) but the width the title
    ///   view was given stays, too narrow in landscape after portrait and, put right by hand, too wide in portrait after
    ///   landscape. The bar measures the view again when it is put back into the item, which is done while the phone turns
    ///   (inside the rotation's animation, so the title is the width of its new slot in the last frame, not a beat after).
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

/// A child of the screen's hosting controller; its appearance and size-change callbacks are the screen's.
final class TitleViewFitController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        fit()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in self?.measureAgain() }, completion: { [weak self] _ in self?.fit() })
    }

    /// The screen's size changed: the bar is laid out for the new size by now (inside the animation), the title view is put
    /// back into the item so the bar gives it the slot's new width, and anything it makes too wide is cut to the slot.
    func measureAgain() {
        guard let item = parent?.navigationItem, let titleView = item.titleView else { return }
        item.titleView = nil
        item.titleView = titleView
        parent?.navigationController?.navigationBar.layoutIfNeeded()
        fit()
    }

    func fit() {
        guard let titleView = parent?.navigationItem.titleView, let slot = titleView.superview?.bounds else { return }
        if let frame = TitleViewFit.corrected(titleView.frame, in: slot) { titleView.frame = frame }
    }
}
