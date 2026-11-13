import HermesChat
import SwiftUI
import Testing
@testable import Hermes

/// The transcript's scroll model: a send follows the reply only until the new user message reaches the top of the
/// visible area, from then on nothing moves the view by itself (keyboard up or down, streaming, the composer growing),
/// the user's own drag cancels following at any time, and the jump button offers (and on tap follows) the end.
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

    // MARK: Events

    @Test("a send follows the end until the message reaches the top, then stops")
    func sendFollowsUntilLanded() {
        #expect(follow(false, [.sent]))
        #expect(!follow(true, [.sent, .anchorLanded]))
        #expect(!follow(true, [.sent, .anchorLanded, .anchorLanded]), "landing twice changes nothing")
    }

    @Test("the reply start is the transcript's, under the id its row was first shown with; a turn arms the stop only at the end")
    func replyStartEntryFollowsTheRow() {
        var presentation = RowPresentation()
        func update(_ items: [TranscriptItem], replyStart: String?) {
            presentation.update(
                items: items, answered: [], requests: [], display: .init(), pinsWindow: false, replyStartItemID: replyStart
            )
        }
        let asked = TranscriptItem.user(UserMessage(id: "u1", text: "u1"))
        update([asked], replyStart: nil)
        #expect(presentation.replyStartEntryID == nil, "no reply yet")
        let streaming = AssistantMessage(id: "live-1-assistant-1", text: "a", isStreaming: true)
        update([asked, .assistant(streaming)], replyStart: "live-1-assistant-1")
        #expect(presentation.replyStartEntryID == "live-1-assistant-1#0")
        // The bubble is re-keyed to its stored id when the turn completes: the row keeps the id it was shown with.
        update([asked, .assistant(AssistantMessage(id: "row-7", text: "a"))], replyStart: "row-7")
        #expect(presentation.replyStartEntryID == "live-1-assistant-1#0")
        #expect(ChatFollowRule.turnArmsReplyStop(isFollowing: true))
        #expect(!ChatFollowRule.turnArmsReplyStop(isFollowing: false), "a reader who is away is not pulled to the end")
    }

    @Test("the finger moving the content away from the end stops following; back at the end it follows again")
    func scrollEvents() {
        let far = ChatFollowRule.belowThreshold + 1
        #expect(ChatFollowRule.scrollEvent(phase: .interacting, distance: far, isFollowing: true) == .userScrolled)
        #expect(ChatFollowRule.scrollEvent(phase: .decelerating, distance: far, isFollowing: true) == .userScrolled)
        #expect(ChatFollowRule.scrollEvent(phase: .interacting, distance: 3, isFollowing: true) == nil, "a touch that keeps the end")
        #expect(ChatFollowRule.scrollEvent(phase: .interacting, distance: -20, isFollowing: true) == nil, "a bounce past the end")
        #expect(ChatFollowRule.scrollEvent(phase: .interacting, distance: far, isFollowing: false) == nil)
        #expect(ChatFollowRule.scrollEvent(phase: .interacting, distance: 0, isFollowing: false) == .reachedEnd)
        #expect(ChatFollowRule.scrollEvent(phase: .decelerating, distance: -5, isFollowing: false) == .reachedEnd)
        for phase in [ScrollPhase.idle, .tracking, .animating] {
            #expect(ChatFollowRule.scrollEvent(phase: phase, distance: far, isFollowing: true) == nil, "\(phase)")
            #expect(ChatFollowRule.scrollEvent(phase: phase, distance: 0, isFollowing: false) == nil, "\(phase)")
        }
        #expect(follow(false, [.reachedEnd]))
        #expect(!follow(true, [.reachedEnd, .userScrolled]))
    }

    @Test("a queued message that went out by itself does not pull a reader away; the others jump to the end")
    func sendKinds() {
        for following in [true, false] {
            #expect(ChatFollowRule.sendFollows(.message, isFollowing: following))
            #expect(ChatFollowRule.sendFollows(.aside, isFollowing: following))
            #expect(ChatFollowRule.sendArmsReplyStop(.message, isFollowing: following))
            #expect(!ChatFollowRule.sendArmsReplyStop(.aside, isFollowing: following), "a side question has no reply to stop at")
        }
        #expect(ChatFollowRule.sendFollows(.queued, isFollowing: true))
        #expect(!ChatFollowRule.sendFollows(.queued, isFollowing: false))
        #expect(ChatFollowRule.sendArmsReplyStop(.queued, isFollowing: true))
        #expect(!ChatFollowRule.sendArmsReplyStop(.queued, isFollowing: false))
    }

    @Test("a user scroll away from the end cancels following, in any direction and at any distance")
    func dragCancels() {
        #expect(!follow(true, [.userScrolled]))
        #expect(!follow(true, [.sent, .userScrolled]), "a drag before the reply landed")
        // Once cancelled, nothing but a send, the button or the finger returning to the end resumes it.
        #expect(!follow(true, [.userScrolled, .userScrolled, .openSettled(atEnd: false), .pagedEarlier]))
        #expect(follow(false, [.userScrolled, .jumpTapped]))
        #expect(follow(false, [.userScrolled, .sent]))
        #expect(!follow(false, [.jumpTapped, .userScrolled]), "a drag after the button stops the following again")
    }

    @Test("only the finger and its momentum are the user's scrolling; programmatic scrolls and layout are not")
    func userScrollPhases() {
        #expect(ChatFollowRule.isUserScrolling(.interacting))
        #expect(ChatFollowRule.isUserScrolling(.decelerating))
        for phase in [ScrollPhase.idle, .tracking, .animating] {
            #expect(!ChatFollowRule.isUserScrolling(phase), "\(phase) must never cancel following")
        }
    }

    @Test("tapping the button follows the end until the user scrolls away or a send lands")
    func jumpTapFollows() {
        #expect(follow(false, [.sent, .jumpTapped]))
        #expect(!follow(false, [.jumpTapped, .anchorLanded]))
    }

    @Test("opening lands at the end and follows it while the rows settle; a grace period that ends at the end keeps following")
    func openingSettles() {
        #expect(follow(true, [.openSettled(atEnd: true)]), "an opened chat resting at its end follows it")
        #expect(!follow(true, [.openSettled(atEnd: false)]))
        #expect(!follow(true, [.userScrolled]), "reading from the start of the chat cancels")
        #expect(!follow(true, [.pagedEarlier]))
    }

    @Test("the grace period of opening ends only at the end of the content, or at the limit")
    func openingEndsAtTheEnd() {
        let grace = ChatFollowRule.openGrace
        #expect(!ChatFollowRule.openSettled(elapsed: .milliseconds(300), distance: 0), "not before the grace period")
        #expect(ChatFollowRule.openSettled(elapsed: grace, distance: 0))
        #expect(ChatFollowRule.openSettled(elapsed: grace, distance: ChatFollowRule.belowThreshold), "margin and rounding")
        // A long chat's rows are measured lazily: a scroll to the end of a stale estimate can be dropped, which left the
        // view 14 000 pt short of the end over rows that were not laid out (a blank transcript).
        #expect(!ChatFollowRule.openSettled(elapsed: grace, distance: 14_114), "still short of the end: keep scrolling on")
        #expect(!ChatFollowRule.openSettled(elapsed: grace + .seconds(1), distance: 14_114))
        #expect(!ChatFollowRule.openSettled(elapsed: grace, distance: nil), "nothing measured yet")
        #expect(ChatFollowRule.openSettled(elapsed: ChatFollowRule.openLimit, distance: 14_114), "never longer than the limit")
        #expect(ChatFollowRule.openSettled(elapsed: ChatFollowRule.openLimit, distance: nil))
    }

    // MARK: Pure rules

    @Test("the landing offset puts the message below the navigation bar, whatever the keyboard does")
    func landingOffset() {
        // Content y 5016, a nav bar 116 pt high, 8 pt of air.
        #expect(ChatFollowRule.landingOffset(messageTop: 5016, gap: 8, topInset: 116) == 4892)
        // A message at the very start of the chat: the content origin.
        #expect(ChatFollowRule.landingOffset(messageTop: 8, gap: 8, topInset: 116) == -116)
    }

    @Test("a message has landed when the view is at its offset and real content reaches that far")
    func landing() {
        #expect(ChatFollowRule.hasLanded(offset: 4892, distance: 700, landingOffset: 4892))
        #expect(ChatFollowRule.hasLanded(offset: 4892 - ChatFollowRule.settled, distance: 0, landingOffset: 4892), "rounding")
        #expect(ChatFollowRule.hasLanded(offset: 5100, distance: 12, landingOffset: 4892), "past it")
        #expect(!ChatFollowRule.hasLanded(offset: 4800, distance: 700, landingOffset: 4892), "not there yet")
        #expect(
            !ChatFollowRule.hasLanded(offset: 4892, distance: -30, landingOffset: 4892),
            "estimated rows: content does not reach that far"
        )
    }

    @Test("a landed message that the platform carried past its offset is held there; one in place is left alone")
    func landingHold() {
        #expect(ChatFollowRule.landingHold(offset: 4904, landingOffset: 4892) == 4892, "bottom-aligned content outgrowing the viewport")
        #expect(ChatFollowRule.landingHold(offset: 4892.2, landingOffset: 4892) == nil, "rounding")
        #expect(ChatFollowRule.landingHold(offset: 4892, landingOffset: 4892) == nil)
    }

    @Test("the end is a target only when content extends below, never past the landing offset")
    func endTarget() {
        #expect(ChatFollowRule.endTarget(offset: 100, distance: 34, landingOffset: nil) == 134)
        #expect(ChatFollowRule.endTarget(offset: 100, distance: 34, landingOffset: 120) == 120, "stops at the message")
        #expect(ChatFollowRule.endTarget(offset: 100, distance: 34, landingOffset: 500) == 134)
        #expect(ChatFollowRule.endTarget(offset: 100, distance: 0.2, landingOffset: nil) == nil, "already at the end")
        #expect(ChatFollowRule.endTarget(offset: 100, distance: -40, landingOffset: nil) == nil, "blank space is not content")
        #expect(ChatFollowRule.endTarget(offset: 120, distance: 400, landingOffset: 120) == nil, "already at the landing offset")
        #expect(ChatFollowRule.endTarget(offset: 150, distance: 400, landingOffset: 120) == nil, "never scrolls back to land")
    }

    @Test("the view re-pins only while following and at rest; a drag or an animation in flight is never fought")
    func repinRule() {
        #expect(ChatFollowRule.repinTarget(isFollowing: true, phase: .idle, offset: 10, distance: 34, landingOffset: nil) == 44)
        #expect(ChatFollowRule.repinTarget(isFollowing: false, phase: .idle, offset: 10, distance: 34, landingOffset: nil) == nil)
        for phase in [ScrollPhase.tracking, .interacting, .decelerating, .animating] {
            #expect(
                ChatFollowRule.repinTarget(isFollowing: true, phase: phase, offset: 10, distance: 34, landingOffset: nil) == nil,
                "\(phase)"
            )
        }
    }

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

    @Test("the jump button comes past one distance and goes at a closer one, so a finger at the boundary does not flicker it")
    func jumpButtonHysteresis() {
        let show = ChatFollowRule.jumpShowDistance
        let hide = ChatFollowRule.jumpHideDistance
        #expect(hide < show, "a gap between coming and going is the hysteresis")
        #expect(hide > ChatFollowRule.belowThreshold, "it is already leaving when a scroll back is about to reach the end")
        func below(_ current: Bool, _ distance: CGFloat, following: Bool = false) -> Bool {
            ChatFollowRule.hasContentBelow(current: current, distance: distance, isFollowing: following)
        }
        // Out: it takes more than the hide distance to bring it.
        #expect(!below(false, show), "exactly at the distance is not past it")
        #expect(!below(false, hide + 1))
        #expect(below(false, show + 1))
        // In: it stays through everything between the two, and goes at the closer one.
        #expect(below(true, show + 1))
        #expect(below(true, hide + 1))
        #expect(!below(true, hide))
        #expect(!below(true, 0))
        #expect(!below(true, -30), "pulled past the end")
        // Following never offers it, wherever the view is.
        for current in [true, false] { #expect(!below(current, show * 10, following: true)) }
        // A finger wobbling around the boundary of either distance changes the state once, not with every step.
        var state = false
        var flips = 0
        let up: [CGFloat] = Array(stride(from: hide - 4, through: show + 4, by: 1))
        let down: [CGFloat] = Array(stride(from: show + 4, through: hide - 4, by: -1))
        for distance in up + down {
            let next = below(state, distance)
            if next != state { flips += 1 }
            state = next
        }
        #expect(flips == 2, "up past the show distance and down past the hide distance: \(flips) changes")
        var wobble = false
        var wobbleFlips = 0
        let wobbling: [CGFloat] = [show - 2, show + 2, show - 2, show + 2, show - 2, show + 2, show - 2]
        for distance in wobbling {
            let next = below(wobble, distance)
            if next != wobble { wobbleFlips += 1 }
            wobble = next
        }
        #expect(wobbleFlips == 1, "around the show distance: in once, and it stays")
    }

    // MARK: A whole send, keyboard up and down

    /// The viewport height with the keyboard lowered and raised on the test phone (screen 874, navigation bar 116, the
    /// composer and the keyboard or the home indicator below).
    nonisolated private static let keyboardDown: CGFloat = 606
    nonisolated private static let keyboardUp: CGFloat = 312

    /// A chat of `previous` pt of content (the reader at its end) that sends a message and streams a reply.
    private func sentChat(visible: CGFloat, previous: CGFloat = 5000) -> ScrollSimulator {
        var chat = ScrollSimulator(visibleHeight: visible, content: previous)
        chat.offset = chat.maxOffset
        chat.send(messageHeight: 40)
        return chat
    }

    @Test("a long reply follows until the message is at the top, then never moves the view", arguments: [keyboardDown, keyboardUp])
    func longReplyLandsAndStays(visible: CGFloat) {
        var chat = sentChat(visible: visible)
        #expect(chat.isFollowing)
        var landedAt: CGFloat?
        for _ in 0..<200 {
            chat.grow(by: 22)
            if landedAt == nil, !chat.isFollowing { landedAt = chat.offset }
        }
        #expect(chat.landedOffset == landedAt, "the view stopped at the landing offset and never moved again")
        #expect(chat.offset == chat.expectedLandingOffset)
        #expect(!chat.isFollowing)
        #expect(chat.showsJumpButton, "the reply runs past the bottom edge")
        #expect(chat.moves.allSatisfy { $0 <= chat.expectedLandingOffset }, "never scrolled past the message at the top")
    }

    @Test("keyboard up and down land the message at the very same place")
    func keyboardDoesNotChangeTheLanding() {
        var up = sentChat(visible: Self.keyboardUp)
        var down = sentChat(visible: Self.keyboardDown)
        for _ in 0..<200 {
            up.grow(by: 22)
            down.grow(by: 22)
        }
        #expect(up.offset == down.offset)
        #expect(up.isFollowing == down.isFollowing)
    }

    @Test("a short reply stays within the content: it never scrolls past it and keeps following", arguments: [keyboardDown, keyboardUp])
    func shortReply(visible: CGFloat) {
        var chat = sentChat(visible: visible)
        for _ in 0..<3 { chat.grow(by: 22) }
        #expect(chat.isFollowing, "the message has not reached the top")
        #expect(chat.offset <= chat.maxOffset, "never past the content")
        #expect(chat.distance <= ChatFollowRule.settled)
        #expect(chat.offset < chat.expectedLandingOffset)
        #expect(!chat.showsJumpButton)
    }

    @Test("a chat shorter than the screen fills up and never scrolls while the content fits", arguments: [keyboardDown, keyboardUp])
    func shortChat(visible: CGFloat) {
        var chat = ScrollSimulator(visibleHeight: visible, content: 8)
        chat.offset = chat.maxOffset
        chat.send(messageHeight: 40)
        for _ in 0..<5 { chat.grow(by: 22) }
        #expect(chat.moves.isEmpty, "content that fits the viewport needs no scrolling")
    }

    @Test("a chat of one message lands that message at the top of the view, then holds still", arguments: [keyboardDown, keyboardUp])
    func newChatLands(visible: CGFloat) {
        var chat = ScrollSimulator(visibleHeight: visible, content: 8)
        chat.offset = chat.maxOffset
        chat.send(messageHeight: 40)
        for _ in 0..<300 { chat.grow(by: 22) }
        #expect(!chat.isFollowing)
        #expect(chat.offset == chat.expectedLandingOffset)
        #expect(chat.offset == -chat.topInset + 16, "the message sits right below the navigation bar, where the content starts")
    }

    // MARK: The keyboard and the composer change mid-stream

    @Test("the keyboard raised before the message has landed: the send still lands, nothing gets stuck", arguments: [
        (keyboardDown, keyboardUp), (keyboardUp, keyboardDown),
    ])
    func keyboardChangesBeforeLanding(start: CGFloat, then: CGFloat) {
        var chat = sentChat(visible: start)
        for _ in 0..<4 { chat.grow(by: 22) }
        #expect(chat.isFollowing)
        chat.setVisibleHeight(then)
        for _ in 0..<200 { chat.grow(by: 22) }
        #expect(!chat.isFollowing)
        #expect(chat.offset == chat.expectedLandingOffset)
    }

    @Test("the keyboard rising or leaving after the message landed never moves the reading position", arguments: [
        (keyboardDown, keyboardUp), (keyboardUp, keyboardDown),
    ])
    func keyboardChangesAfterLanding(start: CGFloat, then: CGFloat) {
        var chat = sentChat(visible: start)
        for _ in 0..<100 { chat.grow(by: 22) }
        let reading = chat.offset
        let moved = chat.moves.count
        chat.setVisibleHeight(then)
        for _ in 0..<20 { chat.grow(by: 22) }
        chat.setVisibleHeight(start)
        chat.setVisibleHeight(then)
        #expect(chat.offset == reading)
        #expect(chat.moves.count == moved, "no scroll at all")
        #expect(!chat.isFollowing)
    }

    @Test("a composer that grows or shrinks mid-stream is the keyboard's case: nothing moves", arguments: [keyboardDown, keyboardUp])
    func composerResizes(visible: CGFloat) {
        var chat = sentChat(visible: visible)
        for _ in 0..<100 { chat.grow(by: 22) }
        let reading = chat.offset
        for height in [visible - 40, visible - 80, visible] {
            chat.setVisibleHeight(height)
            chat.grow(by: 22)
        }
        #expect(chat.offset == reading)
    }

    // MARK: The user's drag

    @Test("a drag before the message landed stops following at once; the reply keeps streaming", arguments: [keyboardDown, keyboardUp])
    func dragBeforeLanding(visible: CGFloat) {
        var chat = sentChat(visible: visible)
        for _ in 0..<4 { chat.grow(by: 22) }
        chat.drag(by: -60)
        #expect(!chat.isFollowing)
        let reading = chat.offset
        for _ in 0..<100 { chat.grow(by: 22) }
        #expect(chat.offset == reading, "nothing moves the view after the user touched it")
        #expect(chat.showsJumpButton)
    }

    @Test("after the message landed the user scrolls freely, in both directions, at any time", arguments: [keyboardDown, keyboardUp])
    func dragAfterLanding(visible: CGFloat) {
        var chat = sentChat(visible: visible)
        for _ in 0..<100 { chat.grow(by: 22) }
        let landed = chat.offset
        chat.drag(by: 300)
        #expect(chat.offset == landed + 300)
        chat.grow(by: 22)
        chat.drag(by: -500)
        #expect(chat.offset == landed - 200)
        chat.grow(by: 22)
        #expect(chat.offset == landed - 200, "growth never pulls the reader back")
    }

    @Test("the jump button follows the end, a keyboard change keeps following, a drag stops it", arguments: [keyboardDown, keyboardUp])
    func jumpThenKeyboardThenDrag(visible: CGFloat) {
        var chat = sentChat(visible: visible)
        for _ in 0..<100 { chat.grow(by: 22) }
        chat.tapJump()
        #expect(chat.isFollowing)
        #expect(chat.distance <= ChatFollowRule.settled)
        chat.grow(by: 22)
        #expect(chat.distance <= ChatFollowRule.settled, "the end is followed")
        chat.setVisibleHeight(visible == Self.keyboardUp ? Self.keyboardDown : Self.keyboardUp)
        chat.grow(by: 22)
        #expect(chat.distance <= ChatFollowRule.settled, "still at the end after the keyboard changed")
        #expect(chat.isFollowing)
        chat.drag(by: -10)
        #expect(!chat.isFollowing)
        let reading = chat.offset
        chat.grow(by: 22)
        #expect(chat.offset == reading)
    }
}

/// The scroll view and the transcript view's wiring around `ChatFollowRule`, reduced to numbers: what the view does on
/// every layout change (land the message, re-pin while following), what the user does (drag, tap the button) and what
/// the platform does (clamp the offset to the content). `distance` is measured like the view measures it: how far
/// content extends below the visible bottom edge.
private struct ScrollSimulator {
    var topInset: CGFloat = 116
    var visibleHeight: CGFloat
    var content: CGFloat
    var offset: CGFloat = 0
    var isFollowing = true
    var phase = ScrollPhase.idle
    private var messageTop: CGFloat?
    private let gap: CGFloat = 8
    /// Every offset the view was scrolled to programmatically.
    private(set) var moves: [CGFloat] = []
    private(set) var landedOffset: CGFloat?

    init(visibleHeight: CGFloat, content: CGFloat) {
        self.visibleHeight = visibleHeight
        self.content = content
    }

    var maxOffset: CGFloat { max(content - visibleHeight - topInset, -topInset) }
    var distance: CGFloat { content - (offset + topInset + visibleHeight) }
    var showsJumpButton: Bool {
        ChatFollowRule.showsJumpButton(hasContentBelow: ChatFollowRule.extendsBelow(distance: distance), isFollowing: isFollowing)
    }

    /// Where the sent message lands, as the view derives it.
    var expectedLandingOffset: CGFloat {
        ChatFollowRule.landingOffset(messageTop: sentTop, gap: gap, topInset: topInset)
    }

    private var sentTop: CGFloat = 0
    private var isLanding = false

    private var landingOffset: CGFloat? {
        guard isLanding, let top = messageTop else { return nil }
        return ChatFollowRule.landingOffset(messageTop: top, gap: gap, topInset: topInset)
    }

    /// The user sends: the message and the status line appear at the end of the content.
    mutating func send(messageHeight: CGFloat) {
        let top = content + 16
        sentTop = top
        messageTop = top
        isLanding = true
        isFollowing = ChatFollowRule.following(isFollowing, after: .sent)
        content = top + messageHeight + 30
        layout()
    }

    /// The reply (or anything below the message) grows.
    mutating func grow(by height: CGFloat) {
        content += height
        layout()
    }

    /// The keyboard (or the composer) changes the viewport height: the offset stays, the visible region changes.
    mutating func setVisibleHeight(_ height: CGFloat) {
        visibleHeight = height
        offset = min(offset, maxOffset) // a taller viewport cannot show more than the end
        layout()
    }

    /// The finger drags the content by `delta` (positive reveals later content), at rest before and after.
    mutating func drag(by delta: CGFloat) {
        phase = .interacting
        isLanding = false
        isFollowing = ChatFollowRule.following(isFollowing, after: .userScrolled)
        offset = min(max(offset + delta, -topInset), maxOffset)
        phase = .idle
        layout()
    }

    mutating func tapJump() {
        isLanding = false
        isFollowing = ChatFollowRule.following(isFollowing, after: .jumpTapped)
        if let target = ChatFollowRule.endTarget(offset: offset, distance: distance, landingOffset: nil) { scroll(to: target) }
        layout()
    }

    private mutating func scroll(to target: CGFloat) {
        moves.append(target)
        offset = min(max(target, -topInset), maxOffset)
    }

    /// What the view does with a geometry change, until the layout settles.
    private mutating func layout() {
        for _ in 0..<8 {
            if let limit = landingOffset, ChatFollowRule.hasLanded(offset: offset, distance: distance, landingOffset: limit) {
                if let hold = ChatFollowRule.landingHold(offset: offset, landingOffset: limit) { scroll(to: hold) }
                isLanding = false
                landedOffset = offset
                isFollowing = ChatFollowRule.following(isFollowing, after: .anchorLanded)
            }
            guard let target = ChatFollowRule.repinTarget(
                isFollowing: isFollowing, phase: phase, offset: offset, distance: distance, landingOffset: landingOffset
            ) else { return }
            scroll(to: target)
        }
    }
}
