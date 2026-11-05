import SwiftUI

/// How the transcript scrolls, as pure rules (the view only feeds them scroll phase and distances).
///
/// The model is the one of ChatGPT and Claude, without reserved blank space:
/// - **Send** follows the end while the reply starts to fill in, until the new user message reaches the top of the
///   viewport (`anchorLanded`): from there the reply grows downward past the bottom edge and the reading position stays
///   where it is. Nothing is reserved below the reply, so a short chat just fills up from the bottom.
/// - **Streaming never moves the view** once the message is at the top (or the user scrolled): only an explicit tap on
///   the jump button starts following the end again, and the user's own scrolling stops it. Scrolling back to the end by
///   hand does not start it.
/// - The jump button is offered whenever content extends below the viewport and nothing follows it.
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
        /// The user sent a message: follow the end until that message sits at the top of the viewport.
        case sent
        /// The sent message reached the top of the viewport: the reply streams below it without moving the view.
        case anchorLanded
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
    /// resizing, the keyboard and programmatic scrolls never change it; a tap or a send starts it; the user's own drag or
    /// fling (moving away from the end), the sent message reaching the top and the end of the opening grace period stop it.
    nonisolated static func following(_ current: Bool, after event: Event) -> Bool {
        switch event {
        case .anchorLanded, .openSettled, .pagedEarlier:
            false
        case .jumpTapped, .sent:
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
