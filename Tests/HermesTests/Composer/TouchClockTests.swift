import Testing
import UIKit
@testable import Hermes

/// The times of the touches behind a burst of taps (`ComposerViewModel.registerPrimaryTap` measures between them).
@MainActor
@Suite("TouchClock")
struct TouchClockTests {
    @Test("an action that is not a touch is timed by when it runs, and a touch is taken for one action only")
    func fallsBackToHandlingTime() {
        let clock = TouchClock()
        #expect(clock.touchTime(handledAt: 50) == 50, "VoiceOver's activation: no finger went down")

        clock.began(at: 100)
        #expect(clock.touchTime(handledAt: 100.6) == 100)
        #expect(clock.touchTime(handledAt: 100.7) == 100.7, "the touch was taken by the action before")

        clock.began(at: 200)
        #expect(clock.touchTime(handledAt: 200 + TouchClock.maxLag + 1) == 200 + TouchClock.maxLag + 1, "too old to be this action's")
        clock.began(at: 300)
        #expect(clock.touchTime(handledAt: 299.9) == 299.9, "never later than the moment of handling")
    }

    private func stampers(on window: UIWindow) -> Int {
        window.gestureRecognizers?.filter { $0 is TouchStamper }.count ?? 0
    }

    @Test("the observer listens on the window it is in, and only while it is in it")
    func observerFollowsItsWindow() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let first = UIWindow(windowScene: scene)
        let second = UIWindow(windowScene: scene)
        let observer = TouchClockObserverView(clock: TouchClock())
        first.addSubview(observer)
        #expect(stampers(on: first) == 1)

        second.addSubview(observer)
        #expect(stampers(on: first) == 0, "it left the first window")
        #expect(stampers(on: second) == 1)

        observer.removeFromSuperview()
        #expect(stampers(on: second) == 0)
        #expect(!observer.isUserInteractionEnabled, "it never takes a touch itself")
    }
}
