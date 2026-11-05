import SwiftUI

/// When the transcript follows its end, as pure rules (the view only feeds them scroll phase and distance).
enum ChatFollowRule {
    /// How far (pt) the user may sit above the end and still count as "at the bottom" when coming back to it.
    nonisolated static let tolerance: CGFloat = 32
    /// While the finger drags, leaving the end by more than this (pt) stops following at once.
    nonisolated static let breakaway: CGFloat = 1
    /// Distances below this are "at the end": nothing to re-pin.
    nonisolated static let settled: CGFloat = 0.5

    /// The new follow state. Only the user's own scrolling (dragging, decelerating) changes it; programmatic scrolls,
    /// layout changes and a resting finger keep `current`.
    nonisolated static func isFollowing(phase: ScrollPhase, distance: CGFloat, current: Bool) -> Bool {
        switch phase {
        case .interacting, .decelerating:
            current ? distance <= breakaway : distance <= tolerance
        case .idle, .tracking, .animating:
            current
        }
    }

    /// Whether a change of the scrollable extent re-pins to the end: only while following, at rest, and not at the end.
    nonisolated static func shouldRepin(phase: ScrollPhase, isFollowing: Bool, distance: CGFloat) -> Bool {
        guard isFollowing, distance > settled else { return false }
        switch phase {
        case .idle: return true
        case .tracking, .interacting, .decelerating, .animating: return false
        }
    }
}
