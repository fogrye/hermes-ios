import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A back swipe with the keyboard up: UIKit takes the keyboard's safe area away as the swipe begins, though the keyboard stays
/// on screen with the page; the composer and the transcript fell behind it (`keepsKeyboardRoomInBackSwipe`).
@MainActor
struct KeepsKeyboardRoomTests {
    private struct Screen: View {
        let held: CGFloat?
        let contentBottom: (CGFloat) -> Void

        var body: some View {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { contentBottom($0) }
                .keepsBottomRoom(held)
        }
    }

    /// Where the content ends, measured up from the bottom of the window, with `safe` points of bottom safe area there now.
    private func room(held: CGFloat?, safe: CGFloat) throws -> CGFloat {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        defer { window.isHidden = true }
        var bottom: CGFloat = 0
        let host = UIHostingController(rootView: Screen(held: held) { bottom = $0 })
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        host.additionalSafeAreaInsets.bottom = safe - (host.view.safeAreaInsets.bottom - host.additionalSafeAreaInsets.bottom)
        host.view.setNeedsLayout()
        window.layoutIfNeeded()
        return 874 - bottom
    }

    @Test func theRoomStaysWhileTheKeyboardsSafeAreaIsGone() throws {
        #expect(try abs(room(held: 328, safe: 34) - 328) < 1)
    }

    /// After a cancelled swipe the keyboard's safe area comes back in steps (301, then 328 pt): it is topped up, never added to.
    @Test(arguments: [301.0, 328.0, 340.0])
    func theKeyboardsOwnSafeAreaNeverCountsTwice(safe: CGFloat) throws {
        #expect(try abs(room(held: 328, safe: safe) - max(328, safe)) < 1)
    }

    @Test func nothingIsAddedOutsideASwipe() throws {
        #expect(try abs(room(held: nil, safe: 34) - 34) < 1)
    }
}
