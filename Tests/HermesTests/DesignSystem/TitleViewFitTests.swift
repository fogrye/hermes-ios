import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A back swipe that is let go before it completes leaves the chat's title view at its ideal width instead of the width of its
/// slot in the bar (iOS 27.2): `fitsTitleView()` puts it back when the screen reappears.
@MainActor
struct TitleViewFitTests {
    private let slot = CGRect(x: 0, y: 0, width: 258, height: 34)

    @Test func aViewWiderThanItsSlotTakesTheSlot() {
        #expect(TitleViewFit.corrected(CGRect(x: 0, y: 0, width: 726.67, height: 34), in: slot) == slot)
        #expect(TitleViewFit.corrected(CGRect(x: 0, y: 0, width: 258.6, height: 33.67), in: slot) == slot)
    }

    @Test func aViewThatFitsItsSlotIsLeftAlone() {
        #expect(TitleViewFit.corrected(slot, in: slot) == nil)
        #expect(TitleViewFit.corrected(CGRect(x: 0, y: 0, width: 258.4, height: 34), in: slot) == nil)
        #expect(TitleViewFit.corrected(CGRect(x: 0, y: 0, width: 120, height: 34), in: slot) == nil)
    }

    @Test func aSlotThatIsNotLaidOutYetIsNoReference() {
        let wide = CGRect(x: 0, y: 0, width: 726, height: 34)
        #expect(TitleViewFit.corrected(wide, in: .zero) == nil)
        #expect(TitleViewFit.corrected(wide, in: CGRect(x: 0, y: 0, width: 0, height: 34)) == nil)
    }

    // MARK: Hosted

    private static let longTitle = String(repeating: "A very long chat title that certainly overflows ", count: 4)

    private func mounted() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(
            rootView: NavigationStack {
                Color.clear
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) { Text(Self.longTitle).lineLimit(1) }
                        ToolbarItem(placement: .topBarTrailing) { Button("More") {} }
                    }
                    .fitsTitleView()
            }
        )
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private static func controllers(in controller: UIViewController) -> [UIViewController] {
        [controller] + controller.children.flatMap { controllers(in: $0) }
    }

    private func titleViewAndFitter(in window: UIWindow) -> (UIView, UIViewController)? {
        guard let root = window.rootViewController else { return nil }
        let all = Self.controllers(in: root)
        guard
            let titleView = all.compactMap({ $0.navigationItem.titleView }).first,
            let fitter = all.first(where: { $0 is TitleViewFitController })
        else { return nil }
        return (titleView, fitter)
    }

    @Test func theScreenReappearingPutsAnIdealWidthTitleBackInItsSlot() async throws {
        let window = try mounted()
        defer { window.isHidden = true }
        var found: (UIView, UIViewController)?
        #expect(await eventually(timeout: .seconds(10)) {
            window.layoutIfNeeded()
            found = self.titleViewAndFitter(in: window)
            return found != nil && (found?.0.superview?.bounds.width ?? 0) > 0
        }, "the title view never reached the bar")
        let (titleView, fitter) = try #require(found)
        let slot = try #require(titleView.superview).bounds
        // What UIKit leaves after a cancelled back swipe: the view at the width of its content, in a slot that did not change.
        titleView.frame = CGRect(x: 0, y: 0, width: 900, height: slot.height)
        fitter.viewDidAppear(false)
        #expect(titleView.frame == slot, "the title view is \(titleView.frame) in a slot of \(slot)")
    }

    @Test func theScreenAppearingWithATitleThatFitsChangesNothing() async throws {
        let window = try mounted()
        defer { window.isHidden = true }
        var found: (UIView, UIViewController)?
        #expect(await eventually(timeout: .seconds(10)) {
            window.layoutIfNeeded()
            found = self.titleViewAndFitter(in: window)
            return found != nil && (found?.0.superview?.bounds.width ?? 0) > 0
        }, "the title view never reached the bar")
        let (titleView, fitter) = try #require(found)
        let before = titleView.frame
        fitter.viewDidAppear(false)
        #expect(titleView.frame == before)
    }

    @Test func aTurnedScreenGivesTheTitleViewTheWidthOfItsNewSlotBothWays() async throws {
        let window = try mounted()
        defer { window.isHidden = true }
        var found: (UIView, UIViewController)?
        #expect(await eventually(timeout: .seconds(10)) {
            window.layoutIfNeeded()
            found = self.titleViewAndFitter(in: window)
            return found != nil && (found?.0.superview?.bounds.width ?? 0) > 0
        }, "the title view never reached the bar")
        let (titleView, fitter) = try #require(found)
        let fitterController = try #require(fitter as? TitleViewFitController)
        let portraitSlot = try #require(titleView.superview).bounds

        // The phone is turned: the window is wider, the bar is laid out for it, the fitter is told as the transition runs.
        window.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
        window.layoutIfNeeded()
        fitterController.measureAgain()
        let landscapeView = try #require(fitterController.parent?.navigationItem.titleView)
        let landscapeSlot = try #require(landscapeView.superview).bounds
        #expect(landscapeSlot.width > portraitSlot.width, "the slot did not grow: \(landscapeSlot) after \(portraitSlot)")
        #expect(landscapeView.frame == landscapeSlot, "the title view is \(landscapeView.frame) in a slot of \(landscapeSlot)")

        // And back: the view is never left wider than the slot it is in.
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.layoutIfNeeded()
        fitterController.measureAgain()
        let backView = try #require(fitterController.parent?.navigationItem.titleView)
        let backSlot = try #require(backView.superview).bounds
        #expect(backSlot.width < landscapeSlot.width, "the slot did not shrink: \(backSlot) after \(landscapeSlot)")
        #expect(backView.frame == backSlot, "the title view is \(backView.frame) in a slot of \(backSlot)")
    }
}
