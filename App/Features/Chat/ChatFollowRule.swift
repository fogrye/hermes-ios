import SwiftUI

/// How the transcript scrolls, as pure rules (the view only feeds them scroll phase, offsets and distances).
///
/// The model is the one of ChatGPT and Claude, without reserved blank space:
/// - **Send** jumps to the end and follows it: the sent message, then thinking, reasoning, tool rows, approvals and the
///   streaming reply grow right above the composer. It follows until the top of the turn's reply (its first block of
///   text, never the thinking or the tool rows before it) reaches the top of the viewport (below the navigation bar):
///   from there the reply grows downward past the bottom edge and nothing moves the view any more. Nothing is reserved
///   below the reply, so a short chat or a short reply just fills up from the bottom and keeps following.
/// - **Nothing moves the view by itself** once the reply is at the top, or the user scrolled away: streaming growth, the
///   composer resizing and the keyboard rising or leaving change what is hidden, never the reading position.
/// - **The user moving the content away from the end stops following at once**, wherever the view is (a touch that does
///   not move the content, a bounce past the end and a keyboard drag that leaves the content where it is do not count).
///   Getting back to the end by the finger (or tapping the jump button) follows again, with the same stop rule for the
///   turn as long as the reply has not reached the top yet.
/// - **The jump button shows only while the end is not followed** and content extends well below the viewport (with
///   hysteresis, see `hasContentBelow`), so it is hidden whenever the view sits at the end following it.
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
    nonisolated enum Event: Equatable {
        /// The user sent a message: follow the end until the reply of that turn sits at the top of the viewport.
        case sent
        /// The reply reached the top of the viewport: it streams below without moving the view.
        case anchorLanded
        /// The user tapped the jump button: scroll to the latest content and follow it.
        case jumpTapped
        /// The grace period after opening a chat (which lands at the end and follows it while the rows settle) is over,
        /// with the view at the end of the content or short of it.
        case openSettled(atEnd: Bool)
        /// Older rows were paged in: the reader is away from the end.
        case pagedEarlier
        /// The finger (or the momentum it left) moved the content away from the end.
        case userScrolled
        /// The finger (or its momentum) brought the view back to the end.
        case reachedEnd
    }

    /// Whether the end is followed (new content scrolls into view) after `event`. Streaming growth, the composer
    /// resizing, the keyboard and programmatic scrolls never change it; a tap, a send or the finger returning to the end
    /// starts it; the user's own scroll away from the end, the reply reaching the top and a grace period that ended short
    /// of the end stop it. An opened chat that rests at its end keeps following it.
    nonisolated static func following(_ current: Bool, after event: Event) -> Bool {
        switch event {
        case .anchorLanded, .pagedEarlier, .userScrolled: false
        case .jumpTapped, .sent, .reachedEnd: true
        case let .openSettled(atEnd): atEnd
        }
    }

    /// How a message that reaches the transcript is treated.
    nonisolated enum SendKind: Equatable {
        /// The user sent it (Send, Edit & Resend, Regenerate, a queued message's Send now, a steer): jump to the end,
        /// follow it, stop at the top of the reply.
        case message
        /// A queued message that went out by itself when the turn ended: the reader is not pulled away from what they read;
        /// a transcript that follows its end keeps following, with the stop rule armed for the new turn.
        case queued
        /// A side question (`/btw`, `/bg`): jump to the end and follow it, there is no reply of the transcript's turn to stop at.
        case aside
    }

    /// Whether the view jumps to the end and follows it for a message of `kind`.
    nonisolated static func sendFollows(_ kind: SendKind, isFollowing: Bool) -> Bool {
        switch kind {
        case .message, .aside: true
        case .queued: isFollowing
        }
    }

    /// Whether the stop rule (follow until the reply's top reaches the top) is armed for a message of `kind`.
    nonisolated static func sendArmsReplyStop(_ kind: SendKind, isFollowing: Bool) -> Bool {
        switch kind {
        case .message: true
        case .queued: isFollowing
        case .aside: false
        }
    }

    /// How long opening a chat keeps the end pinned at least (rows measured late and content that loads move the end).
    nonisolated static let openGrace = Duration.seconds(1.5)
    /// The longest it keeps trying to reach the end of a long chat.
    nonisolated static let openLimit = Duration.seconds(6)

    /// Whether the opening grace period is over. After `grace` it ends once the end is reached: the rows above the
    /// reader are measured as they come into view, so the content height keeps changing for a while; ending then would
    /// leave the view short of the end. Never later than `limit`. `distance` is `nil` before the first measurement.
    nonisolated static func openSettled(
        elapsed: Duration, distance: CGFloat?, grace: Duration = openGrace, limit: Duration = openLimit
    ) -> Bool {
        if elapsed >= limit { return true }
        guard elapsed >= grace, let distance else { return false }
        return isAtEnd(distance: distance)
    }

    /// Whether `phase` is the user's own scrolling (a drag in progress or its momentum), as opposed to the programmatic
    /// scrolls and the layout settling that must never cancel following.
    nonisolated static func isUserScrolling(_ phase: ScrollPhase) -> Bool {
        switch phase {
        case .interacting, .decelerating: true
        case .idle, .tracking, .animating: false
        }
    }

    /// What the user's scrolling does to following, if anything: the content moved away from the end while the end is
    /// followed stops it; the finger bringing the view back to the end (a fling into the end, a bounce past it) starts it.
    /// A touch or a drag that leaves the content within `belowThreshold` of the end changes nothing, so a tap, a keyboard
    /// dragged away that does not move the content, or a rubber band at the end never lose the end.
    nonisolated static func scrollEvent(phase: ScrollPhase, distance: CGFloat, isFollowing: Bool) -> Event? {
        guard isUserScrolling(phase) else { return nil }
        if isAtEnd(distance: distance) { return isFollowing ? nil : .reachedEnd }
        return isFollowing ? .userScrolled : nil
    }

    // MARK: Landing the reply of a sent message

    /// The content offset at which the reply whose top is at content y `messageTop` sits `gap` below the navigation bar
    /// (`topInset` high): the offset at which a send stops following.
    nonisolated static func landingOffset(messageTop: CGFloat, gap: CGFloat, topInset: CGFloat) -> CGFloat {
        messageTop - gap - topInset
    }

    /// Whether the reply has really reached the top: the view is at (or past) its landing offset *and* content reaches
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

    // MARK: Collapsing rows while following

    /// How long an update that pulls the followed end up is held back (`holdsCollapse`): long enough for what follows a
    /// collapse within a few frames (the tool row that joins, the status line a moment after it) to land in the same step,
    /// short enough that the collapse itself still reads as immediate.
    nonisolated static let collapseGrace = Duration.milliseconds(150)

    /// Whether an update waits for what arrives right after it. While the end is followed (at rest) it stays put, so a row
    /// that gets shorter (the streaming reasoning collapsing into "Thought for 4s", a tool group folding) pulls everything above
    /// the end down, and the status line or the next row joining a few frames later pushes it up again. `netChange` is how
    /// much the update changes the height of the content from the top of the screen down (negative: shorter). An update that
    /// does not shorten the content is never held, and the one that follows it replaces it, so what a quick succession
    /// leaves is one step in one direction.
    nonisolated static func holdsCollapse(isFollowing: Bool, phase: ScrollPhase, netChange: CGFloat) -> Bool {
        isFollowing && phase == .idle && netChange < -settled
    }

    // MARK: The jump button

    /// Whether real content (not the spacer) extends below the viewport by more than rounding and the margin.
    nonisolated static func extendsBelow(distance: CGFloat) -> Bool {
        distance > belowThreshold
    }

    /// Whether the view rests at the end of the content, within rounding and the margin (also when it is pulled past it).
    nonisolated static func isAtEnd(distance: CGFloat) -> Bool {
        !extendsBelow(distance: distance)
    }

    /// Whether the jump-to-latest button shows: content extends below the viewport and nothing is following it.
    nonisolated static func showsJumpButton(hasContentBelow: Bool, isFollowing: Bool) -> Bool {
        hasContentBelow && !isFollowing
    }

    /// How far (pt) below the visible bottom edge content has to extend before the jump button comes, and how close to the end
    /// the reader has to be for it to go. The gap is the hysteresis: a finger resting or wobbling around one distance (the
    /// end's `belowThreshold` is where following starts and stops) never shows and hides the button over and over, and the
    /// button is already on its way out when a scroll back (a fling, the finger) reaches the end. A reader a few points above
    /// the end has nothing to jump to.
    nonisolated static let jumpShowDistance: CGFloat = 48
    nonisolated static let jumpHideDistance: CGFloat = 24

    /// Whether the jump button is offered after a measurement: `current` is what it is now. Following never offers it (the end is
    /// where the view is going or is); otherwise it appears past `jumpShowDistance` and stays until the reader is within
    /// `jumpHideDistance` of the end.
    nonisolated static func hasContentBelow(current: Bool, distance: CGFloat, isFollowing: Bool) -> Bool {
        if isFollowing { return false }
        return distance > (current ? jumpHideDistance : jumpShowDistance)
    }

    /// Whether the stop rule is armed for a turn that began (`message.start`) whoever sent its message: another client's turn,
    /// or one already running when the chat opened. As for a queued message that goes out by itself, only a transcript that
    /// follows its end is armed: the reply lands at the top and stops it; a reader who is away is never pulled to the end.
    nonisolated static func turnArmsReplyStop(isFollowing: Bool) -> Bool {
        isFollowing
    }
}
