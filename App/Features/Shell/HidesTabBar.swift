import SwiftUI
import UIKit

extension View {
    /// Hides the tab bar while this screen is on top of its navigation stack, in step with the push and pop.
    ///
    /// `toolbarVisibility(.hidden, for: .tabBar)` is not used for this: SwiftUI hides the bar at the start of the push
    /// but only shows it again once the pop has finished, so the bar pops in after the screen below has landed. This
    /// drives `UITabBarController.setTabBarHidden(_:animated:)` from the screen's appearance callbacks instead. The bar
    /// stays hidden for the whole of an interactive back swipe (it would cover the composer when the swipe is paused or
    /// let go), and fades in quickly once the pop is committed. A back button or programmatic pop is certain from the
    /// start, so the bar fades in as it begins. Push hides the bar at once.
    func hidesTabBar() -> some View {
        background { TabBarHider().frame(width: 0, height: 0).allowsHitTesting(false) }
    }
}

/// What a hider's screen leaving does to the tab bar.
nonisolated enum TabBarDisappearance: Equatable {
    case keepHidden
    case showNow
    case fadeInAlongside
    case fadeInWhenCommitted

    static let fadeDuration: TimeInterval = 0.18

    static func decide(otherHiderOnScreen: Bool, hasTransition: Bool, isInteractive: Bool) -> Self {
        if otherHiderOnScreen { return .keepHidden }
        guard hasTransition else { return .showNow }
        return isInteractive ? .fadeInWhenCommitted : .fadeInAlongside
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
            || Self.hasHider(in: transitionCoordinator?.viewController(forKey: .to))
        let coordinator = transitionCoordinator
        switch TabBarDisappearance.decide(
            otherHiderOnScreen: others, hasTransition: coordinator != nil, isInteractive: coordinator?.isInteractive ?? false
        ) {
        case .keepHidden:
            break
        case .showNow:
            tabBarController.setTabBarHidden(false, animated: false)
        case .fadeInAlongside:
            Self.fadeIn(tabBarController)
        case .fadeInWhenCommitted:
            // A back swipe in progress: the bar stays away, the composer must stay uncovered at every frame of the
            // gesture, paused ones included. It fades in only once the finger is up and the pop will complete.
            coordinator?.notifyWhenInteractionChanges { context in
                guard !context.isCancelled else { return }
                Self.fadeIn(tabBarController)
            }
            coordinator?.animate(alongsideTransition: nil) { context in
                if !context.isCancelled, tabBarController.isTabBarHidden {
                    tabBarController.setTabBarHidden(false, animated: false)
                }
            }
            Self.hideAgainIfCancelled(coordinator, in: tabBarController)
        }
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
        // follows the bar).
        Self.cancelFade(tabBarController)
        tabBarController.setTabBarHidden(hidden, animated: false)
    }

    /// Shows the bar with a short fade, however long the transition around it runs (`setTabBarHidden(_:animated: true)`
    /// would take the transition's duration). The screen below is landing, so the bar's inset change is not seen.
    private static func fadeIn(_ tabBarController: UITabBarController) {
        guard tabBarController.isTabBarHidden else { return }
        tabBarController.setTabBarHidden(false, animated: false)
        tabBarController.tabBar.alpha = 0
        UIView.animate(withDuration: TabBarDisappearance.fadeDuration, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            tabBarController.tabBar.alpha = 1
        }
    }

    private static func cancelFade(_ tabBarController: UITabBarController) {
        tabBarController.tabBar.layer.removeAllAnimations()
        tabBarController.tabBar.alpha = 1
    }

    /// A back swipe that does not complete: the chat stays, so the bar must be gone (it was never shown, unless a
    /// committed pop was taken back by the system).
    private static func hideAgainIfCancelled(
        _ coordinator: UIViewControllerTransitionCoordinator?, in tabBarController: UITabBarController
    ) {
        coordinator?.animate(alongsideTransition: nil) { context in
            guard context.isCancelled, !hiders(in: tabBarController).allObjects.isEmpty else { return }
            cancelFade(tabBarController)
            tabBarController.setTabBarHidden(true, animated: false)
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
