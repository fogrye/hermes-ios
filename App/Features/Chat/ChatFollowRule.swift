import SwiftUI

/// How the transcript scrolls, as pure rules (the view only feeds them scroll phase, offsets and distances).
///
/// The model is the one of ChatGPT and Claude, without reserved blank space:
/// - **Send** follows the end while the reply starts to fill in, until the new user message reaches the top of the
///   viewport (below the navigation bar): from there the reply grows downward past the bottom edge and nothing moves
///   the view any more. Nothing is reserved below the reply, so a short chat just fills up from the bottom.
/// - **Nothing moves the view by itself** once the message is at the top, or the user touched the transcript: streaming
///   growth, the composer resizing and the keyboard rising or leaving change what is hidden, never the reading position.
///   Only an explicit tap on the jump button (or a send) starts following the end again.
/// - **Any drag or fling of the user stops following at once**, wherever the view is.
/// - The jump button is offered whenever content extends below the viewport and nothing follows it.
///
/// Every input is a measurement that is the same with the keyboard raised or lowered (`distance` is how far real content
/// extends below the visible bottom edge, `offset` the content offset): the keyboard only changes the viewport height and
/// the bottom inset, and the rule never looks at either.
enum ChatFollowRule {
    /// Real content this far (pt) below the visible bottom edge or more is "extends below the viewport": the jump
    /// button shows. Less is rounding and the bottom margin.
    nonisolated static let belowThreshold: CGFloat = 8
    /// Distances and offsets closer than this (pt) are "the same place": nothing to re-pin.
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
        /// The finger (or the momentum it left) moves the transcript: any drag, in any direction, at any distance.
        case userScrolled
    }

    /// Whether the end is followed (new content scrolls into view) after `event`. Streaming growth, the composer
    /// resizing, the keyboard and programmatic scrolls never change it; a tap or a send starts it; the user's own drag or
    /// fling, the sent message reaching the top and the end of the opening grace period stop it.
    nonisolated static func following(_ current: Bool, after event: Event) -> Bool {
        switch event {
        case .anchorLanded, .openSettled, .pagedEarlier, .userScrolled: false
        case .jumpTapped, .sent: true
        }
    }

    /// How long opening a chat keeps the end pinned at least (the lazily measured rows settle).
    nonisolated static let openGrace = Duration.seconds(1.5)
    /// The longest it keeps trying to reach the end of a long chat.
    nonisolated static let openLimit = Duration.seconds(6)

    /// Whether the opening grace period is over. After `openGrace` it ends once the end is reached: a long chat's rows
    /// are measured lazily, so the estimated height keeps growing as they are, and a scroll to the end of a stale
    /// estimate can be dropped; ending then would leave the view short of the end, over rows that are not laid out
    /// (a blank transcript). Never later than `openLimit`. `distance` is `nil` before the first measurement.
    nonisolated static func openSettled(elapsed: Duration, distance: CGFloat?) -> Bool {
        if elapsed >= openLimit { return true }
        guard elapsed >= openGrace, let distance else { return false }
        return !extendsBelow(distance: distance)
    }

    /// Whether `phase` is the user's own scrolling (a drag in progress or its momentum), as opposed to the programmatic
    /// scrolls and the layout settling that must never cancel following.
    nonisolated static func isUserScrolling(_ phase: ScrollPhase) -> Bool {
        switch phase {
        case .interacting, .decelerating: true
        case .idle, .tracking, .animating: false
        }
    }

    // MARK: Landing a sent message

    /// The content offset at which the message whose top is at content y `messageTop` sits `gap` below the navigation bar
    /// (`topInset` high): the offset at which a send stops following.
    nonisolated static func landingOffset(messageTop: CGFloat, gap: CGFloat, topInset: CGFloat) -> CGFloat {
        messageTop - gap - topInset
    }

    /// Whether the message has really reached the top: the view is at (or past) its landing offset *and* content reaches
    /// that far (`distance` is not negative). Rows far from the viewport only have estimated heights, so a scroll toward a
    /// landing the content cannot reach yet is clamped back; that does not count, the end keeps being followed.
    nonisolated static func hasLanded(offset: CGFloat, distance: CGFloat, landingOffset: CGFloat) -> Bool {
        offset >= landingOffset - settled && distance >= 0
    }

    /// Where to put the view once the message has landed, when it overshot the landing offset: a scroll view that keeps
    /// a short transcript bottom-aligned carries the view a few points past it as the content first outgrows the
    /// viewport. `nil` when the view is where the message belongs.
    nonisolated static func landingHold(offset: CGFloat, landingOffset: CGFloat) -> CGFloat? {
        abs(offset - landingOffset) > settled ? landingOffset : nil
    }

    // MARK: Moving the view

    /// The content offset that shows the end of the content (the offset plus how far content still extends below it),
    /// or `nil` when the view is already there. While a message is landing (`landingOffset`), no further than the offset
    /// that puts it at the top. Never past the content: a short reply stays where it is.
    nonisolated static func endTarget(offset: CGFloat, distance: CGFloat, landingOffset: CGFloat?) -> CGFloat? {
        guard distance > settled else { return nil }
        var target = offset + distance
        if let landingOffset { target = min(target, landingOffset) }
        return target - offset > settled ? target : nil // forward only: never scrolls back toward a landing offset
    }

    /// Where a change of the scrollable extent (or the end of a scroll) re-pins the view: only while following and at
    /// rest. A drag, a fling and a programmatic scroll in flight are never fought; they finish first.
    nonisolated static func repinTarget(
        isFollowing: Bool, phase: ScrollPhase, offset: CGFloat, distance: CGFloat, landingOffset: CGFloat?
    ) -> CGFloat? {
        guard isFollowing, phase == .idle else { return nil }
        return endTarget(offset: offset, distance: distance, landingOffset: landingOffset)
    }

    // MARK: The jump button

    /// Whether real content (not the spacer) extends below the viewport by more than rounding and the margin.
    nonisolated static func extendsBelow(distance: CGFloat) -> Bool {
        distance > belowThreshold
    }

    /// Whether the jump-to-latest button shows: content extends below the viewport and nothing is following it.
    nonisolated static func showsJumpButton(hasContentBelow: Bool, isFollowing: Bool) -> Bool {
        hasContentBelow && !isFollowing
    }
}
