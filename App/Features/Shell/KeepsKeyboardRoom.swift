import SwiftUI
import UIKit

extension View {
    /// Keeps a chat's composer and transcript above the keyboard while a back swipe is under way.
    ///
    /// UIKit announces the keyboard as gone the moment an interactive pop *begins*, though it stays up and moves with the page:
    /// SwiftUI takes the keyboard's safe area away, and the composer and the messages dropped behind the keyboard for as long as
    /// the finger was down (and jumped back when it let go). While the swipe runs, the bottom safe area this screen had when it
    /// began is filled up with padding. Only what is missing is added, so the keyboard's own safe area, which comes back in steps
    /// after a cancelled swipe, never counts twice.
    func keepsKeyboardRoomInBackSwipe() -> some View { modifier(KeyboardRoomKeeper()) }

    /// The layout half of `keepsKeyboardRoomInBackSwipe`: at least `held` points of bottom safe area.
    func keepsBottomRoom(_ held: CGFloat?, measured: @escaping (CGFloat) -> Void = { _ in }) -> some View {
        GeometryReader { proxy in
            let bottom = proxy.safeAreaInsets.bottom
            safeAreaPadding(.bottom, held.map { max(0, $0 - bottom) } ?? 0)
                .onChange(of: bottom, initial: true) { _, bottom in measured(bottom) }
        }
    }
}

private struct KeyboardRoomKeeper: ViewModifier {
    /// The bottom safe area to keep; `nil` outside a back swipe.
    @State private var held: CGFloat?
    /// The bottom safe area now. A holder, not state: the keyboard changes it and nothing draws it.
    @State private var room = Room()

    private final class Room {
        var bottom: CGFloat = 0
        var isSwiping = false
    }

    func body(content: Content) -> some View {
        content
            .keepsBottomRoom(held) { [room, $held] bottom in
                room.bottom = bottom
                // The keyboard has its safe area back after a cancelled swipe: what it does next is followed again.
                if let kept = $held.wrappedValue, !room.isSwiping, bottom >= kept - 0.5 { $held.wrappedValue = nil }
            }
            .background {
                BackSwipeObserver { [room, $held] phase in
                    switch phase {
                    case .began:
                        room.isSwiping = true
                        $held.wrappedValue = room.bottom
                    case .ended:
                        room.isSwiping = false
                        if room.bottom >= ($held.wrappedValue ?? 0) - 0.5 { $held.wrappedValue = nil }
                    }
                }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
    }
}

/// Tells when an interactive pop of this screen begins and when it is over (popped or cancelled).
private struct BackSwipeObserver: UIViewControllerRepresentable {
    enum Phase { case began, ended }

    let changed: (Phase) -> Void

    func makeUIViewController(context: Context) -> BackSwipeController { BackSwipeController() }
    func updateUIViewController(_ controller: BackSwipeController, context: Context) { controller.changed = changed }
}

/// A child of the screen's hosting controller; its appearance callbacks are the screen's.
private final class BackSwipeController: UIViewController {
    var changed: ((BackSwipeObserver.Phase) -> Void)?

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard let transitionCoordinator, transitionCoordinator.isInteractive else { return }
        changed?(.began)
        transitionCoordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.changed?(.ended) }
    }
}
