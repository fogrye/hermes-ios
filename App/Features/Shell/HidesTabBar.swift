import SwiftUI
import UIKit

extension View {
    /// Hides the tab bar while this screen is on top of its navigation stack, in step with the push and pop.
    ///
    /// `toolbarVisibility(.hidden, for: .tabBar)` is not used for this: SwiftUI hides the bar at the start of the push
    /// but only shows it again once the pop has finished, so the bar pops in after the screen below has landed. This
    /// drives `UITabBarController.setTabBarHidden(_:animated:)` from inside the navigation transition instead, which is
    /// what UIKit's `hidesBottomBarWhenPushed` does: the bar fades in as the pop starts (also for a back swipe, and
    /// fades out again when the swipe is let go before the halfway point).
    func hidesTabBar() -> some View {
        background { TabBarHider().frame(width: 0, height: 0).allowsHitTesting(false) }
    }
}

private struct TabBarHider: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> TabBarHiderController { TabBarHiderController() }
    func updateUIViewController(_ controller: TabBarHiderController, context: Context) {}
}

/// A child of the screen's hosting controller; its appearance callbacks are the screen's.
///
/// The bar is hidden exactly while at least one hider is on screen. Counting the hiders (instead of reacting to
/// each callback alone) keeps the bar hidden when one chat replaces another, whichever callback comes first.
private final class TabBarHiderController: UIViewController {
    /// The hiders whose screens are on screen, per tab bar controller.
    private static let onScreen = NSMapTable<UITabBarController, NSHashTable<TabBarHiderController>>.weakToStrongObjects()

    private weak var registeredIn: UITabBarController?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard let tabBarController else { return }
        registeredIn = tabBarController
        Self.hiders(in: tabBarController).add(self)
        update(tabBarController, hidden: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard let tabBarController else { return }
        // Another hider on screen (a chat replacing a chat) or about to be: the bar stays hidden.
        let others = Self.hiders(in: tabBarController).allObjects.contains { $0 !== self }
        if others || Self.hasHider(in: transitionCoordinator?.viewController(forKey: .to)) { return }
        update(tabBarController, hidden: false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard let tabBarController = registeredIn else { return }
        Self.hiders(in: tabBarController).remove(self)
        registeredIn = nil
        let hidden = !Self.hiders(in: tabBarController).allObjects.isEmpty
        if tabBarController.isTabBarHidden != hidden { tabBarController.setTabBarHidden(hidden, animated: false) }
    }

    private func update(_ tabBarController: UITabBarController, hidden: Bool) {
        guard tabBarController.isTabBarHidden != hidden else { return }
        // Hiding is immediate: animating it moves the transcript while the screen is on show (its bottom inset
        // follows the bar). Showing animates with the pop, where the screen is on its way out.
        guard !hidden, let coordinator = transitionCoordinator else {
            tabBarController.setTabBarHidden(hidden, animated: false)
            return
        }
        coordinator.animate { _ in
            tabBarController.setTabBarHidden(false, animated: true)
        } completion: { context in
            // A back swipe let go before the halfway point: the screens stay as they were.
            guard context.isCancelled, !Self.hiders(in: tabBarController).allObjects.isEmpty else { return }
            Self.fadeOut(tabBarController)
        }
    }

    /// Fades the bar and then hides it without animation (`setTabBarHidden(_:animated: true)` would move the transcript).
    private static func fadeOut(_ tabBarController: UITabBarController) {
        UIView.animate(withDuration: 0.2) {
            tabBarController.tabBar.alpha = 0
        } completion: { _ in
            if !hiders(in: tabBarController).allObjects.isEmpty { tabBarController.setTabBarHidden(true, animated: false) }
            tabBarController.tabBar.alpha = 1
        }
    }

    private static func hiders(in tabBarController: UITabBarController) -> NSHashTable<TabBarHiderController> {
        if let table = onScreen.object(forKey: tabBarController) { return table }
        let table = NSHashTable<TabBarHiderController>.weakObjects()
        onScreen.setObject(table, forKey: tabBarController)
        return table
    }

    private static func hasHider(in controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        return controller is TabBarHiderController || controller.children.contains { hasHider(in: $0) }
    }
}
