import Testing
@testable import Hermes

struct TabBarDisappearanceTests {
    @Test func anotherHiderOnScreenKeepsTheBarHidden() {
        for interactive in [false, true] {
            #expect(TabBarDisappearance.decide(otherHiderOnScreen: true, hasTransition: true, isInteractive: interactive) == .keepHidden)
        }
        #expect(TabBarDisappearance.decide(otherHiderOnScreen: true, hasTransition: false, isInteractive: false) == .keepHidden)
    }

    @Test func aBackSwipeWaitsUntilThePopIsCommitted() {
        #expect(TabBarDisappearance.decide(otherHiderOnScreen: false, hasTransition: true, isInteractive: true) == .fadeInWhenCommitted)
    }

    @Test func aBackButtonPopFadesInFromTheStart() {
        #expect(TabBarDisappearance.decide(otherHiderOnScreen: false, hasTransition: true, isInteractive: false) == .fadeInAlongside)
    }

    @Test func leavingWithoutATransitionShowsTheBarAtOnce() {
        #expect(TabBarDisappearance.decide(otherHiderOnScreen: false, hasTransition: false, isInteractive: false) == .showNow)
    }

    @Test func theFadeIsQuick() {
        #expect((0.15...0.2).contains(TabBarDisappearance.fadeDuration))
    }
}
