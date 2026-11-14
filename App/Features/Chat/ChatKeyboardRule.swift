import CoreGraphics

/// When dragging the transcript puts the keyboard away, as pure rules (`TranscriptViewController` feeds them what the drag did).
///
/// The system's `.interactive` dismissal only starts once the finger reaches the keyboard, which from the middle of a long
/// transcript is most of the screen. Reading back in history with the keyboard up should not need that: a drag that takes the
/// content a short way toward older messages puts the keyboard away right away, with the system animation, as a flick does.
/// The finger entering the keyboard still drags it interactively (the system does that, the rule steps aside).
enum ChatKeyboardRule {
    /// How far (pt) a drag has to move the content toward older messages, net since the finger went down, before the keyboard
    /// goes. Above the 8 pt that stops following (`ChatFollowRule.belowThreshold`) and a finger's jitter, below the point where the
    /// reader has gone a long way without the keyboard noticing.
    nonisolated static let dismissDistance: CGFloat = 32
    /// How fast (pt/ms, UIKit's unit) a drag that ends has to be going toward older messages to count as a flick.
    nonisolated static let flickVelocity: CGFloat = 0.8
    /// A flick that moved the content less than this (pt) is a jitter with a fast finger, not a scroll.
    nonisolated static let flickMinimumDistance: CGFloat = 12

    /// Whether the keyboard goes while the finger is still down. `movedTowardOlder` is how far the content has moved down the
    /// screen since the drag began (negative: toward newer content, a pull at the end among them).
    nonisolated static func dismissesDuringDrag(movedTowardOlder: CGFloat) -> Bool {
        movedTowardOlder >= dismissDistance
    }

    /// Whether the keyboard goes when the finger lifts. `velocity` is the content offset's (negative: toward older messages).
    nonisolated static func dismissesOnRelease(movedTowardOlder: CGFloat, velocity: CGFloat) -> Bool {
        movedTowardOlder >= flickMinimumDistance && velocity <= -flickVelocity
    }
}
