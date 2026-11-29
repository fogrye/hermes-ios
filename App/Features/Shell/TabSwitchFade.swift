import SwiftUI
import UIKit

/// Cross-fades the content (navigation bar, toolbar items, title and body) when the selected tab changes.
///
/// `UITabBarController` swaps its child controllers without a transition, so each tab's navigation bar and toolbar
/// appear instantly. A touch on the tab bar lays a snapshot of the tab being left over the content container (it is
/// pixel-identical to what it covers); once the selection has changed (`commit()`), the snapshot fades out and the
/// incoming tab shows through. The tab bar itself is not covered. A touch that does not change the tab removes the
/// snapshot again.
@MainActor
final class TabSwitchFade: NSObject, UIGestureRecognizerDelegate {
    fileprivate weak var tabBarController: UITabBarController? {
        didSet {
            guard let bar = tabBarController?.tabBar, bar !== installedOn else { return }
            installedOn = bar
            let press = UILongPressGestureRecognizer(target: self, action: #selector(touched(_:)))
            press.minimumPressDuration = 0
            press.cancelsTouchesInView = false
            press.delaysTouchesBegan = false
            press.delegate = self
            bar.addGestureRecognizer(press)
        }
    }
    private weak var installedOn: UITabBar?
    private var pending: UIView?
    private static let duration: TimeInterval = 0.28

    @objc private func touched(_ press: UILongPressGestureRecognizer) {
        if press.state == .began { capture() }
    }

    nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    private func capture() {
        pending?.removeFromSuperview()
        pending = nil
        // The controller's view sits in per-tab wrappers that are removed on the switch, so the snapshot goes in
        // the tab bar controller's own view, under the tab bar.
        guard !UIAccessibility.isReduceMotionEnabled, let tabs = tabBarController,
              let leaving = tabs.selectedViewController?.view,
              let snapshot = leaving.snapshotView(afterScreenUpdates: false)
        else { return }
        let container = tabs.view!
        snapshot.frame = container.convert(leaving.bounds, from: leaving)
        snapshot.isUserInteractionEnabled = false
        if tabs.tabBar.superview === container {
            container.insertSubview(snapshot, belowSubview: tabs.tabBar)
        } else {
            container.addSubview(snapshot)
        }
        pending = snapshot
        // A touch that does not change the tab (the selected tab again, a drag off the bar) leaves nothing behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak snapshot] in
            guard let snapshot, self?.pending === snapshot else { return }
            snapshot.removeFromSuperview()
            self?.pending = nil
        }
    }

    /// The selection changed: fade the captured tab away over the new one.
    func commit() {
        guard let snapshot = pending else { return }
        pending = nil
        UIView.animate(
            withDuration: Self.duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction],
            animations: { snapshot.alpha = 0 },
            completion: { _ in snapshot.removeFromSuperview() }
        )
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
