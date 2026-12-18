import SwiftUI
import UIKit

/// When the latest finger went down, on the clock UIKit stamps every touch with (`UITouch.timestamp`, seconds since boot: the
/// basis of `ProcessInfo.systemUptime`). The stamp is taken when the touch happens, not when the main thread gets to it, so it
/// tells a hurried burst from slow deliberate taps even when the main thread is busy between them. The time a button's action
/// runs does not: a tap on Send makes the screen redraw (the new row, the control under the finger changing), a busy main thread
/// takes the next two taps of a triple tap only afterwards, and they then look 0.5 s later than the first, long after any window
/// that was measured from when the actions ran.
@MainActor
final class TouchClock {
    /// A touch that went down longer ago than this when an action runs is not taken for the action's own (it did something
    /// else, or the action was not a touch at all: VoiceOver's activation, a hardware key).
    nonisolated static let maxLag: TimeInterval = 5

    private var lastBegan: TimeInterval?

    /// A finger went down at `time`.
    func began(at time: TimeInterval) {
        lastBegan = time
    }

    /// When the touch behind the action that runs at `now` happened: the latest finger-down, taken once, or `now` when there is
    /// none to take (an activation without a touch) or it is too old to be the action's.
    func touchTime(handledAt now: TimeInterval) -> TimeInterval {
        defer { lastBegan = nil }
        guard let began = lastBegan, now - began < Self.maxLag else { return now }
        return min(began, now)
    }
}

/// Feeds a `TouchClock` from the window the view is in: a gesture recognizer that fails at once and cancels nothing, so it
/// only sees where and when every touch of the window begins and never takes part in what a touch does.
struct TouchClockObserver: UIViewRepresentable {
    let clock: TouchClock

    func makeUIView(context: Context) -> TouchClockObserverView {
        TouchClockObserverView(clock: clock)
    }

    func updateUIView(_ view: TouchClockObserverView, context: Context) {}
}

final class TouchClockObserverView: UIView {
    private let recognizer: TouchStamper

    init(clock: TouchClock) {
        recognizer = TouchStamper(clock: clock)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        recognizer.view?.removeGestureRecognizer(recognizer)
        window?.addGestureRecognizer(recognizer)
    }
}

/// Reports the time of each finger-down to a clock. Fails in `touchesBegan`, so the window's own handling of the touch (and
/// every other recognizer's) goes on exactly as without it.
private final class TouchStamper: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let clock: TouchClock

    init(clock: TouchClock) {
        self.clock = clock
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let time = touches.map(\.timestamp).max() { clock.began(at: time) }
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
