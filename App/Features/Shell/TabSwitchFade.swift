import SwiftUI
import UIKit

/// Cross-fades the content (navigation bar, toolbar items, title and body) when the selected tab changes.
///
/// `UITabBarController` swaps its child controllers without a transition, so each tab's navigation bar and toolbar
/// appear instantly, and it announces the change only after it has happened. A touch on the tab bar therefore takes a
/// picture of the tab being left and keeps it detached: nothing is covered while the finger is down, so tapping the
/// selected tab (pop to root, scroll to top) or dragging off the bar changes nothing on screen. When the selection
/// really changes, the picture is laid over the incoming tab in the same turn, before anything is drawn, and fades
/// out. It goes below the tab bar's wrapper, which is never covered or faded.
@MainActor
final class TabSwitchFade: NSObject, UIGestureRecognizerDelegate {
    fileprivate weak var tabBarController: UITabBarController? {
        didSet {
            guard let tabs = tabBarController, tabs !== oldValue else { return }
            observation = tabs.observe(\.selectedIndex, options: []) { [weak self] tabs, _ in
                MainActor.assumeIsolated { self?.fade(over: tabs) }
            }
            let press = UILongPressGestureRecognizer(target: self, action: #selector(touched(_:)))
            press.minimumPressDuration = 0
            press.cancelsTouchesInView = false
            press.delaysTouchesBegan = false
            press.delegate = self
            tabs.tabBar.addGestureRecognizer(press)
        }
    }
    private var observation: NSKeyValueObservation?
    /// The tab being left, as of the last touch on the tab bar.
    private var captured: UIView?
    private weak var fading: UIView?
    private static let duration: TimeInterval = 0.28

    @objc private func touched(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began: capture()
        case .ended, .cancelled, .failed:
            // The selection changes as the finger lifts; a touch that changed nothing leaves nothing behind.
            guard let stale = captured else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if self?.captured === stale { self?.captured = nil }
            }
        default: break
        }
    }

    nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    private func capture() {
        captured = nil
        guard !UIAccessibility.isReduceMotionEnabled, let tabs = tabBarController,
              let leaving = tabs.selectedViewController?.view,
              let snapshot = leaving.snapshotView(afterScreenUpdates: false)
        else { return }
        snapshot.frame = tabs.view.convert(leaving.bounds, from: leaving)
        snapshot.isUserInteractionEnabled = false
        captured = snapshot
    }

    /// The selection changed: lay the captured tab over the new one, under the tab bar, and fade it away.
    private func fade(over tabs: UITabBarController) {
        fading?.removeFromSuperview()
        guard let snapshot = captured, let container = tabs.view, var bar = tabs.tabBar.superview else { return }
        captured = nil
        // The tab bar sits in wrappers of its own inside the container.
        while let up = bar.superview, up !== container { bar = up }
        guard bar.superview === container else { return }
        container.insertSubview(snapshot, belowSubview: bar)
        fading = snapshot
        // Core Animation directly: UIKit changes the selection with UIView animations disabled, so `UIView.animate`
        // started here would finish at once.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = Self.duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { snapshot.removeFromSuperview() } }
        snapshot.layer.opacity = 0
        snapshot.layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }
}

extension View {
    /// Finds the enclosing tab bar controller for `fade`.
    func tabSwitchFade(_ fade: TabSwitchFade) -> some View {
        background { TabFadeAnchor(fade: fade).frame(width: 0, height: 0).allowsHitTesting(false) }
    }
}

private struct TabFadeAnchor: UIViewControllerRepresentable {
    let fade: TabSwitchFade
    func makeUIViewController(context: Context) -> AnchorController { AnchorController() }
    func updateUIViewController(_ controller: AnchorController, context: Context) { controller.fade = fade }

    final class AnchorController: UIViewController {
        weak var fade: TabSwitchFade?
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            fade?.tabBarController = tabBarController
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            fade?.tabBarController = tabBarController
        }
    }
}
