import HermesChat
import SwiftUI
import Testing
@testable import Hermes

/// The transcript's scroll model: a send anchors the user message at the top, streaming never moves the view, the jump
/// button offers (and, on tap, follows) the end, and the user's own scrolling cancels following.
@Suite("Chat scroll rules")
struct ChatScrollRuleTests {
    /// Folds events over the follow state, as the view does.
    private func follow(_ start: Bool, _ events: [ChatFollowRule.Event]) -> Bool {
        events.reduce(start) { ChatFollowRule.following($0, after: $1) }
    }

    private func user(_ id: String) -> ChatRow {
        .user(UserMessage(id: id, text: id))
    }

    private func answer(_ id: String) -> ChatRow {
        .assistant(AssistantMessage(id: id, text: id))
    }

    // MARK: Send anchors the user message

    @Test("a send stops following: the message is anchored at the top, nothing chases the reply")
    func sendDoesNotFollow() {
        #expect(!follow(true, [.sent]))
        #expect(!follow(false, [.sent]))
    }

    @Test("a send anchors the newest user message, whatever follows it")
    func sendAnchorsTheNewestUserMessage() {
        #expect(TranscriptTurns.anchorID(in: []) == nil)
        #expect(TranscriptTurns.anchorID(in: [answer("a0")]) == nil)
        #expect(TranscriptTurns.anchorID(in: [user("u0"), answer("a0"), user("u1")]) == "u1")
        #expect(TranscriptTurns.anchorID(in: [user("u0"), answer("a0"), user("u1"), answer("a1"), answer("a2")]) == "u1")
    }

    @Test("nothing is grouped until something is sent; then from the oldest message sent since the screen opened")
    func groupingStartsAtTheFirstSend() {
        let rows = [user("u0"), answer("a0"), user("u1"), answer("a1"), user("u2"), answer("a2")]
        #expect(TranscriptTurns.groupStart(in: rows, sends: 0) == nil, "opening a chat renders it flat, at its end")
        #expect(TranscriptTurns.groupStart(in: rows, sends: 1) == 4)
        #expect(TranscriptTurns.groupStart(in: rows, sends: 2) == 2)
        #expect(TranscriptTurns.groupStart(in: rows, sends: 3) == 0)
        #expect(TranscriptTurns.groupStart(in: rows, sends: 9) == 0, "never past the first user message")
        #expect(TranscriptTurns.groupStart(in: [answer("a0")], sends: 1) == nil)
    }

    @Test("a turn is a user message and the rows that answer it, and keeps its identity as the reply grows")
    func turnsKeepTheirIdentity() {
        var rows = [user("u0"), answer("a0"), user("u1")]
        var turns = TranscriptTurns.turns(in: rows, from: 0)
        #expect(turns.map(\.id) == ["turn:u0", "turn:u1"])
        #expect(turns.map { $0.rows.map(\.id) } == [["u0", "a0"], ["u1"]])

        // The reply streams in, a new send follows: the turns already there keep their ids.
        rows += [answer("a1"), user("u2")]
        turns = TranscriptTurns.turns(in: rows, from: 0)
        #expect(turns.map(\.id) == ["turn:u0", "turn:u1", "turn:u2"])
        #expect(turns.map { $0.rows.map(\.id) } == [["u0", "a0"], ["u1", "a1"], ["u2"]])
        #expect(turns.flatMap(\.rows).map(\.id) == rows.map(\.id), "every row is in exactly one turn, in order")
        #expect(
            turns.allSatisfy { turn in !rows.contains { $0.id == turn.id } },
            "a turn's id never clashes with a row's id"
        )
    }

    @Test("turns from the middle leave the older rows to the flat part")
    func turnsFromTheMiddle() {
        let rows = [user("u0"), answer("a0"), user("u1"), answer("a1")]
        let turns = TranscriptTurns.turns(in: rows, from: 2)
        #expect(turns.map { $0.rows.map(\.id) } == [["u1", "a1"]])
        #expect(TranscriptTurns.turns(in: rows, from: 3).map { $0.rows.map(\.id) } == [["a1"]])
    }

    // MARK: Streaming never moves the view

    @Test("streaming growth, layout and idle scroll updates leave following off")
    func streamingNeverFollows() {
        let updates = (0..<20).map { ChatFollowRule.Event.scrolled(phase: .idle, distance: CGFloat($0) * 40) }
        #expect(!follow(false, [.sent] + updates))
        #expect(!follow(false, [.sent, .scrolled(phase: .animating, distance: 0), .scrolled(phase: .tracking, distance: 900)]))
        // Even a drag back to the very end does not start following: only the button does.
        #expect(!follow(false, [.sent, .scrolled(phase: .interacting, distance: 0), .scrolled(phase: .decelerating, distance: 0)]))
        // And nothing re-pins while not following.
        #expect(!ChatFollowRule.shouldRepin(phase: .idle, isFollowing: false, distance: 400))
    }

    @Test("the view re-pins only while following, at rest, and short of the end")
    func repinRule() {
        #expect(ChatFollowRule.shouldRepin(phase: .idle, isFollowing: true, distance: 34))
        #expect(!ChatFollowRule.shouldRepin(phase: .idle, isFollowing: true, distance: 0.2), "already at the end")
        #expect(!ChatFollowRule.shouldRepin(phase: .idle, isFollowing: false, distance: 34))
        for phase in [ScrollPhase.tracking, .interacting, .decelerating, .animating] {
            #expect(!ChatFollowRule.shouldRepin(phase: phase, isFollowing: true, distance: 34), "never fight a drag or an animation")
        }
    }

    // MARK: The jump button

    @Test("the button shows whenever real content extends below the viewport, and not while following")
    func jumpButtonVisibility() {
        #expect(!ChatFollowRule.extendsBelow(distance: 0), "at the end")
        #expect(!ChatFollowRule.extendsBelow(distance: -30), "blank space, not content, is below")
        #expect(!ChatFollowRule.extendsBelow(distance: ChatFollowRule.belowThreshold), "rounding and margin")
        #expect(ChatFollowRule.extendsBelow(distance: ChatFollowRule.belowThreshold + 1))
        #expect(ChatFollowRule.extendsBelow(distance: 2000))
        #expect(ChatFollowRule.showsJumpButton(hasContentBelow: true, isFollowing: false))
        #expect(!ChatFollowRule.showsJumpButton(hasContentBelow: true, isFollowing: true), "following: already there")
        #expect(!ChatFollowRule.showsJumpButton(hasContentBelow: false, isFollowing: false))
    }

    @Test("tapping the button follows the end until the user scrolls away")
    func jumpTapFollows() {
        #expect(follow(false, [.sent, .jumpTapped]))
        // The animated scroll to the end, the growth that comes with it and a resting finger keep it…
        #expect(follow(false, [.jumpTapped, .scrolled(phase: .animating, distance: 300), .scrolled(phase: .idle, distance: 40)]))
        // …a finger on the end (overscroll bounce included) does too…
        #expect(follow(false, [.jumpTapped, .scrolled(phase: .interacting, distance: 0), .scrolled(phase: .decelerating, distance: -12)]))
        // …and a new send ends it.
        #expect(!follow(false, [.jumpTapped, .sent]))
    }

    // MARK: The user's drag cancels

    @Test("dragging or flinging away from the end cancels following at once")
    func dragCancels() {
        #expect(!follow(true, [.scrolled(phase: .interacting, distance: 5)]))
        #expect(!follow(true, [.scrolled(phase: .decelerating, distance: ChatFollowRule.breakaway + 0.5)]))
        // Once cancelled, returning to the end by hand does not resume it.
        #expect(!follow(true, [.scrolled(phase: .interacting, distance: 200), .scrolled(phase: .interacting, distance: 0)]))
        #expect(!follow(true, [.scrolled(phase: .interacting, distance: 200), .jumpTapped, .scrolled(phase: .interacting, distance: 3)]))
    }

    // MARK: Opening a chat

    @Test("opening lands at the end and follows it while the rows settle; the grace period ends it")
    func openingSettles() {
        #expect(follow(true, [.scrolled(phase: .idle, distance: 120)]), "layout settling keeps the end pinned")
        #expect(!follow(true, [.openSettled]))
        #expect(!follow(true, [.openSettled, .scrolled(phase: .idle, distance: 120)]))
        #expect(!follow(true, [.scrolled(phase: .interacting, distance: 60)]), "reading from the start of the chat cancels")
    }
}
