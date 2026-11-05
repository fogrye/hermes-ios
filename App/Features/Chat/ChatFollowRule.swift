import SwiftUI

/// How the transcript scrolls, as pure rules (the view only feeds them scroll phase and distances).
///
/// The model is the one of ChatGPT and Claude:
/// - **Send** scrolls the new user message to the top of the viewport (`TranscriptTurns.anchorID`). The turn it
///   starts is laid out at least a viewport tall (`TurnFill`), which makes that possible while the reply is short.
/// - **Streaming never moves the view.** The reply grows downward past the bottom edge; the reading position stays
///   where it is. Only an explicit tap on the jump button starts following the end, and the user's own scrolling stops
///   it again. Scrolling back to the end by hand does not start it.
/// - The jump button is offered whenever real content (not the blank space under a short reply) extends below the
///   viewport.
enum ChatFollowRule {
    /// Real content this far (pt) below the visible bottom edge or more is "extends below the viewport": the jump
    /// button shows. Less is rounding and the bottom margin.
    nonisolated static let belowThreshold: CGFloat = 8
    /// While the finger drags, leaving the end by more than this (pt) stops following at once.
    nonisolated static let breakaway: CGFloat = 1
    /// Distances below this are "at the end": nothing to re-pin.
    nonisolated static let settled: CGFloat = 0.5

    /// What happened to the transcript, as far as following the end is concerned.
    enum Event: Equatable {
        /// The user sent a message: it is anchored at the top and nothing follows.
        case sent
        /// The user tapped the jump button: scroll to the latest content and follow it.
        case jumpTapped
        /// The grace period after opening a chat (which lands at the end and follows it while the rows settle) is over.
        case openSettled
        /// Older rows were paged in: the reader is away from the end.
        case pagedEarlier
        /// A scroll or layout measurement: the phase and how far (pt) real content extends below the visible bottom.
        case scrolled(phase: ScrollPhase, distance: CGFloat)
    }

    /// Whether the end is followed (new content scrolls into view) after `event`. Streaming growth, the composer
    /// resizing, the keyboard and programmatic scrolls never change it; only a tap starts it and only the user's own
    /// drag or fling (moving away from the end), a new send or the end of the opening grace period stop it.
    nonisolated static func following(_ current: Bool, after event: Event) -> Bool {
        switch event {
        case .sent, .openSettled, .pagedEarlier:
            false
        case .jumpTapped:
            true
        case let .scrolled(phase, distance):
            switch phase {
            case .interacting, .decelerating: current && distance <= breakaway
            case .idle, .tracking, .animating: current
            }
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

    /// Whether real content (not the spacer) extends below the viewport by more than rounding and the margin.
    nonisolated static func extendsBelow(distance: CGFloat) -> Bool {
        distance > belowThreshold
    }

    /// Whether the jump-to-latest button shows: content extends below the viewport and nothing is following it.
    nonisolated static func showsJumpButton(hasContentBelow: Bool, isFollowing: Bool) -> Bool {
        hasContentBelow && !isFollowing
    }
}
