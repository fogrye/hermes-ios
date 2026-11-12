import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The transcript's collection view controller, hosted in a real window: it opens at the end on the first layout, an update
/// touches only the cells whose item changed, following the end and the reading position behave as `ChatFollowRule` says,
/// and the controller is freed with its screen.
@MainActor
@Suite("Transcript collection", .serialized)
struct TranscriptControllerTests {
    private static let insets = UIEdgeInsets(top: 116, left: 0, bottom: 134, right: 0)

    /// What the controller's paging throttle reads: the tests move it instead of waiting.
    @MainActor
    private final class TestClock {
        var now = ContinuousClock.now
    }

    @MainActor
    private final class Host {
        let state = TranscriptScrollState()
        let controller: TranscriptViewController
        var window: UIWindow?
        var configured: [String] = []
        var input: TranscriptInput

        init(
            items: [TranscriptCellItem],
            hasEarlier: Bool = false,
            openGrace: Duration = ChatFollowRule.openGrace,
            openLimit: Duration = ChatFollowRule.openLimit,
            clock: @escaping () -> ContinuousClock.Instant = { .now }
        ) throws {
            controller = TranscriptViewController(
                state: state, actions: Self.actions(), pixel: 1.0 / 3, openGrace: openGrace, openLimit: openLimit, clock: clock
            )
            input = TranscriptInput(
                items: items, hasEarlier: hasEarlier, sendCount: 0, sendKind: .message, replyStartID: nil,
                newestRequestRowID: nil, sideCardCount: 0,
                jump: nil, insets: TranscriptControllerTests.insets,
                environment: TranscriptEnvironment(
                    openURL: OpenURLAction { _ in .discarded }, showToast: ShowToastAction(), markdownMedia: nil,
                    markdownFiles: nil, chatFiles: nil, canvasResolver: nil
                )
            )
            controller.cellConfigured = { [weak self] in self?.configured.append($0) }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            self.window = window
            controller.update(input, actions: Self.actions(), toggleTurn: { _ in })
            window.rootViewController = controller
            window.makeKeyAndVisible()
        }

        static func actions() -> ChatRowActions {
            ChatRowActions(
                toggle: { _ in }, openAttachment: { _, _ in }, retryMessage: { _ in }, retryTurn: {}, editMessage: { _ in },
                regenerate: { _ in }, answerApproval: { _, _ in }, dismissSide: { _ in }, branchTurn: { _ in }, turnText: { _ in "" },
                showArtifacts: { _ in }, retrySide: { _ in }, answerClarify: { _, _ in },
                images: MediaImageLoader(dashboard: FakeDashboard())
            )
        }

        func update(_ items: [TranscriptCellItem]) {
            input.items = items
            push()
        }

        func push() {
            controller.update(input, actions: Self.actions(), toggleTurn: { _ in })
        }

        var collection: UICollectionView { controller.collectionView }

        /// The finger drags the content by `delta` (positive reveals later content) and lets go.
        func drag(by delta: CGFloat) {
            let view = controller.collectionView!
            view.forcedDragging = true
            controller.scrollViewWillBeginDragging(view)
            view.contentOffset.y += delta
            view.forcedDragging = false
            controller.scrollViewDidEndDragging(view, willDecelerate: false)
        }

        /// A user message, `rows` rows of thinking and tools, and then the reply `replyBlocks` blocks long: what the
        /// transcript holds while a turn streams (`replyBlocks` 0: no reply text yet).
        func turn(base: [TranscriptCellItem], thinking: Int, replyBlocks: Int) -> [TranscriptCellItem] {
            var items = base
            items.append(TranscriptControllerTests.block(0, id: "u1"))
            for index in 0..<thinking { items.append(TranscriptControllerTests.block(3000 + index, id: "t#\(index)")) }
            for index in 0..<replyBlocks { items.append(TranscriptControllerTests.block(index, id: "r1#\(index)")) }
            return items
        }

        /// The reply start's top on screen, relative to the top of the visible area.
        func replyTop() -> CGFloat? {
            guard let frame = controller.layout.frame(of: "r1#0") else { return nil }
            return frame.minY + 10 - collection.contentOffset.y - collection.adjustedContentInset.top
        }

        /// How far content still extends below the visible bottom edge.
        var distance: CGFloat {
            collection.contentSize.height + collection.adjustedContentInset.bottom
                - (collection.contentOffset.y + collection.bounds.height)
        }

        /// Lets the layout and the lazily measured rows come to rest: waits until the content size and the offset have not
        /// changed for three ticks (never longer than the timeout), instead of sleeping a fixed time.
        func settle(timeout: Duration = .seconds(5)) async {
            let deadline = ContinuousClock.now + timeout
            var last: (CGFloat, CGFloat)?
            var stableTicks = 0
            while ContinuousClock.now < deadline, stableTicks < 3 {
                try? await Task.sleep(for: .milliseconds(30))
                window?.layoutIfNeeded()
                let now = (collection.contentSize.height, collection.contentOffset.y)
                stableTicks = last.map { $0 == now } == true ? stableTicks + 1 : 0
                last = now
            }
        }

        /// Polls `condition` (laying the window out first, so a layout pass is never what it waits for) until it holds or the
        /// timeout passes.
        func wait(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                window?.layoutIfNeeded()
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            window?.layoutIfNeeded()
            return condition()
        }

        func close() {
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }
    }

    private static func block(_ index: Int, text: String? = nil, id: String? = nil) -> TranscriptCellItem {
        let text = text ?? "Paragraph \(index). The migration finished without errors, the tests pass and the follow-up work is listed in the pull request description."
        return TranscriptCellItem(
            id: id ?? "m#\(index)", gap: 10,
            content: .block(
                messageID: "m", block: MarkdownParser.parse(text).first, isStreaming: false, isLast: false, fadesIn: false
            )
        )
    }

    private static func blocks(_ range: Range<Int>) -> [TranscriptCellItem] { range.map { block($0) } }

    @Test("a long chat opens at its end on the first layout, with no jump button")
    func opensAtTheEnd() async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        #expect(abs(host.distance) < 1, "the view starts \(host.distance) pt short of the end")
        #expect(host.collection.contentOffset.y > 1000)
        #expect(host.state.isFollowing)
        #expect(!host.state.hasContentBelow)
        // Only what is on screen has a cell: nowhere near 300 were made.
        #expect(host.configured.count < 40, "\(host.configured.count) cells were made for the first frame")
        host.close()
    }

    @Test("a short chat sits at the bottom of the viewport")
    func shortChatIsBottomAligned() async throws {
        let host = try Host(items: Self.blocks(0..<2))
        await host.settle()
        let layout = host.controller.layout
        let last = try #require(layout.frame(of: "m#1"))
        let visibleBottom = host.collection.contentOffset.y + host.collection.bounds.height
            - host.collection.adjustedContentInset.bottom
        #expect(abs(last.maxY + TranscriptViewController.endMargin - visibleBottom) < 1)
        #expect(host.collection.contentOffset.y == -host.collection.adjustedContentInset.top)
        host.close()
    }

    @Test("a streamed batch reconfigures only the item that changed and keeps following the end")
    func streamingTouchesOnlyTheTail() async throws {
        let host = try Host(items: Self.blocks(0..<120))
        await host.settle()
        host.configured.removeAll()
        var items = Self.blocks(0..<120)
        items[119] = Self.block(119, text: String(repeating: "A much longer tail paragraph that wraps. ", count: 12))
        host.update(items)
        await host.settle()
        #expect(host.configured == ["m#119"], "reconfigured: \(host.configured)")
        #expect(abs(host.distance) < 1, "still following the end")

        host.configured.removeAll()
        items.append(Self.block(120))
        host.update(items)
        await host.settle()
        #expect(abs(host.distance) < 1)
        #expect(!host.configured.contains("m#0"))
        host.close()
    }

    @Test("a reader who scrolled away is not moved by streaming below, and the jump button offers the end")
    func readerStays() async throws {
        let host = try Host(items: Self.blocks(0..<200))
        await host.settle()
        host.drag(by: -3000)
        #expect(!host.state.isFollowing)
        await host.settle()
        let offset = host.collection.contentOffset.y
        var items = Self.blocks(0..<200)
        items[199] = Self.block(199, text: String(repeating: "More text arriving below. ", count: 30))
        items.append(Self.block(200))
        host.update(items)
        await host.settle()
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "streaming moved the reading position")
        #expect(host.state.hasContentBelow)
        host.close()
    }

    @Test("older rows prepended above keep the item the reader sees at the same screen y")
    func prependKeepsThePlace() async throws {
        let host = try Host(items: Self.blocks(100..<300))
        await host.settle()
        host.drag(by: -2500)
        await host.settle()
        let layout = host.controller.layout
        let visibleTop = host.collection.contentOffset.y + host.collection.adjustedContentInset.top
        let index = try #require(layout.firstIndex(reaching: visibleTop))
        let id = "m#\(100 + index)"
        let before = try #require(layout.frame(of: id)).minY - host.collection.contentOffset.y
        host.update(Self.blocks(60..<300))
        await host.settle()
        let after = try #require(layout.frame(of: id)).minY - host.collection.contentOffset.y
        #expect(abs(after - before) < 0.5, "the item moved from y=\(before) to y=\(after)")
        host.close()
    }

    @Test("a send follows thinking and tools past the user message and stops when the reply's top reaches the top")
    func sendFollowsThenStopsAtTheReply() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.input.sendCount = 1
        host.input.sendKind = .message
        host.update(host.turn(base: base, thinking: 0, replyBlocks: 0))
        await host.settle()
        #expect(host.state.isFollowing, "a send follows the end")
        #expect(abs(host.distance) < 1)

        // Thinking and tool rows grow past a screen: the user message leaves the top, the end stays in view.
        for count in 1...20 {
            host.update(host.turn(base: base, thinking: count, replyBlocks: 0))
            await host.settle()
            #expect(host.state.isFollowing, "stopped while thinking (\(count) rows)")
            #expect(abs(host.distance) < 1)
        }
        let message = try #require(host.controller.layout.frame(of: "u1"))
        #expect(message.maxY < host.collection.contentOffset.y + host.collection.adjustedContentInset.top,
                "the user message did not leave the screen: the view stopped at it")

        // The reply appears and grows: followed until its top is at the top of the viewport.
        host.input.replyStartID = "r1#0"
        var landedAt: Int?
        for count in 1...30 {
            host.update(host.turn(base: base, thinking: 20, replyBlocks: count))
            await host.settle()
            if landedAt == nil, !host.state.isFollowing { landedAt = count }
            if landedAt == nil { #expect(abs(host.distance) < 1, "lost the end at reply block \(count)") }
        }
        #expect(landedAt != nil, "never stopped")
        let top = try #require(host.replyTop())
        #expect(top >= 0 && top < 20, "the reply landed at y=\(top) below the top of the visible area")
        #expect(host.state.hasContentBelow, "the jump button appears when the reply stops")

        // From there nothing moves the view.
        let offset = host.collection.contentOffset.y
        for count in 31...36 {
            host.update(host.turn(base: base, thinking: 20, replyBlocks: count))
            await host.settle()
        }
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "the reply streaming below moved the view")
        #expect(!host.state.isFollowing)
        host.close()
    }

    @Test("a user scroll away stops following at once, a touch that moves nothing does not, and back at the end it follows again")
    func userScrollCancelsAndResumes() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.input.sendCount = 1
        host.update(host.turn(base: base, thinking: 6, replyBlocks: 0))
        await host.settle()
        host.drag(by: -3)
        await host.settle()
        #expect(host.state.isFollowing, "a drag that leaves the end where it is changes nothing")
        #expect(abs(host.distance) < 1)

        host.drag(by: -400)
        #expect(!host.state.isFollowing, "scrolling up stops following at once")
        await host.settle()
        #expect(host.state.hasContentBelow, "the jump button shows with it")
        let offset = host.collection.contentOffset.y
        host.update(host.turn(base: base, thinking: 12, replyBlocks: 0))
        await host.settle()
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "streaming moved a reader who scrolled up")

        host.drag(by: 10_000)
        #expect(host.state.isFollowing, "back at the end the transcript follows again")
        await host.settle()
        #expect(abs(host.distance) < 1)
        #expect(!host.state.hasContentBelow, "the jump button is gone with it")

        // The stop rule of the turn is still armed: the reply lands at the top and stops the following.
        host.input.replyStartID = "r1#0"
        for count in 1...30 { host.update(host.turn(base: base, thinking: 12, replyBlocks: count)); await host.settle() }
        #expect(!host.state.isFollowing)
        let top = try #require(host.replyTop())
        #expect(top >= 0 && top < 20, "the reply landed at y=\(top)")
        host.close()
    }

    @Test("the jump button follows again and the reply stops it at the top, with the same rule")
    func jumpResumesWithTheStopRule() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.input.sendCount = 1
        host.input.replyStartID = "r1#0"
        host.update(host.turn(base: base, thinking: 4, replyBlocks: 1))
        await host.settle()
        host.drag(by: -500)
        #expect(!host.state.isFollowing)
        host.state.jumpToBottom()
        #expect(host.state.isFollowing)
        #expect(await host.wait { abs(host.distance) < 1 })
        for count in 2...30 { host.update(host.turn(base: base, thinking: 4, replyBlocks: count)); await host.settle() }
        #expect(!host.state.isFollowing, "the reply reached the top")
        let top = try #require(host.replyTop())
        #expect(top >= 0 && top < 20, "the reply landed at y=\(top)")
        host.close()
    }

    @Test("a turn another client started (no send here) follows the end and stops at its reply's top, with the arrow")
    func foreignTurnStopsAtTheReply() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.input.turnCount = 1
        host.input.replyStartID = "r1#0"
        for count in 1...30 { host.update(host.turn(base: base, thinking: 4, replyBlocks: count)); await host.settle() }
        #expect(!host.state.isFollowing, "the reply reached the top")
        #expect(try #require(host.replyTop()) >= 0 && host.replyTop()! < 20, "the reply did not land at the top")
        #expect(host.state.hasContentBelow, "the arrow shows")
        let offset = host.collection.contentOffset.y
        for count in 31...36 { host.update(host.turn(base: base, thinking: 4, replyBlocks: count)); await host.settle() }
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "the reply streaming below moved the view")
        host.close()
    }

    @Test("a turn another client started neither pulls a reader who scrolled away nor gives them a stop")
    func foreignTurnLeavesAReaderAlone() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.drag(by: -1500)
        await host.settle()
        let offset = host.collection.contentOffset.y
        host.input.turnCount = 1
        host.input.replyStartID = "r1#0"
        for count in 1...10 { host.update(host.turn(base: base, thinking: 4, replyBlocks: count)); await host.settle() }
        #expect(!host.state.isFollowing)
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "a foreign turn moved a reader")
        host.close()
    }

    @Test("a keyboard that rises or leaves keeps the end while following and never moves a landed reply")
    func keyboardInsets() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.input.sendCount = 1
        host.update(host.turn(base: base, thinking: 6, replyBlocks: 0))
        await host.settle()
        let closed = host.input.insets
        for bottom in [closed.bottom + 300, closed.bottom, closed.bottom + 300] {
            host.input.insets.bottom = bottom
            host.push()
            await host.settle()
            #expect(host.state.isFollowing)
            #expect(abs(host.distance) < 1, "the end left the view with the inset at \(bottom)")
        }
        host.input.replyStartID = "r1#0"
        for count in 1...30 { host.update(host.turn(base: base, thinking: 6, replyBlocks: count)); await host.settle() }
        #expect(!host.state.isFollowing, "landed with the keyboard up")
        let landed = host.collection.contentOffset.y
        for bottom in [closed.bottom, closed.bottom + 300, closed.bottom] {
            host.input.insets.bottom = bottom
            host.push()
            await host.settle()
            #expect(abs(host.collection.contentOffset.y - landed) < 0.5, "the keyboard moved the landed reply (inset \(bottom))")
            #expect(!host.state.isFollowing)
        }
        host.close()
    }

    @Test("a queued message that goes out by itself does not pull a reader away, a side question does")
    func queuedAndAsideSends() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.drag(by: -1500)
        await host.settle()
        let offset = host.collection.contentOffset.y
        host.input.sendCount = 1
        host.input.sendKind = .queued
        host.update(host.turn(base: base, thinking: 0, replyBlocks: 0))
        await host.settle()
        #expect(!host.state.isFollowing)
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5)

        host.input.sendCount = 2
        host.input.sendKind = .aside
        host.push()
        #expect(host.state.isFollowing, "a side question jumps to the end")
        #expect(await host.wait { abs(host.distance) < 1 })
        host.close()
    }

    @Test("a side answer arriving out of sight dots the jump button, and the jump brings the end back")
    func sideCardDotAndJump() async throws {
        let host = try Host(items: Self.blocks(0..<150))
        await host.settle()
        host.drag(by: -3000)
        await host.settle()
        host.input.sideCardCount = 1
        host.push()
        #expect(host.state.hasNewCard)
        #expect(host.state.hasContentBelow)
        host.state.jumpToBottom()
        #expect(await host.wait { abs(host.distance) < 1 && host.state.isFollowing && !host.state.hasNewCard },
                "jump left distance \(host.distance) offset \(host.collection.contentOffset.y)")
        host.close()
    }

    @Test("Show in Chat scrolls the entry to the top and stops following")
    func jumpRequestRevealsTheEntry() async throws {
        let host = try Host(items: Self.blocks(0..<200))
        await host.settle()
        host.input.jump = TranscriptJump(rowID: "m", entryID: "m#50")
        host.push()
        await host.settle()
        let frame = try #require(host.controller.layout.frame(of: "m#50"))
        #expect(abs(frame.minY - host.collection.contentOffset.y - host.collection.adjustedContentInset.top) < 1)
        #expect(!host.state.isFollowing)
        host.close()
    }

    @Test("a request card arriving below a landed reply is scrolled into view once")
    func requestIsRevealed() async throws {
        let base = Self.blocks(0..<150)
        let host = try Host(items: base)
        await host.settle()
        host.input.sendCount = 1
        host.input.replyStartID = "r1#0"
        for count in 1...30 { host.update(host.turn(base: base, thinking: 4, replyBlocks: count)); await host.settle() }
        #expect(!host.state.isFollowing, "the reply landed")
        #expect(abs(host.distance) > 100)
        host.input.newestRequestRowID = "request-1"
        host.push()
        #expect(await host.wait { abs(host.distance) < 1 }, "the card stayed out of sight")
        host.close()
    }

    @Test("near the top the next page is requested after a user scroll only, once, and again after the throttle")
    func pagingTrigger() async throws {
        let clock = TestClock()
        let host = try Host(items: Self.blocks(100..<300), hasEarlier: true, clock: { clock.now })
        var requested = 0
        host.controller.showEarlier = { requested += 1 }
        await host.settle()
        let top = -host.collection.adjustedContentInset.top

        // The view reaches the top by itself (layout, a jump): nothing pages in without a user scroll.
        host.collection.contentOffset.y = top
        await host.settle()
        #expect(requested == 0, "a page was requested without the user scrolling")

        // The user drags near the top: one page is requested.
        host.controller.scrollViewWillBeginDragging(host.collection)
        host.collection.contentOffset.y = top + 40
        #expect(await host.wait { requested == 1 }, "no page was requested near the top (\(requested))")

        // Still near the top, inside the throttle: no second request, however much the view moves.
        for step in 1...5 {
            host.collection.contentOffset.y = top + 40 + CGFloat(step) * 7
            host.window?.layoutIfNeeded()
        }
        clock.now += .seconds(1.9)
        host.collection.contentOffset.y = top + 20
        host.window?.layoutIfNeeded()
        #expect(requested == 1, "the throttle let \(requested) requests through")

        // Past the throttle the next movement asks again.
        clock.now += .milliseconds(200)
        host.collection.contentOffset.y = top + 30
        #expect(await host.wait { requested == 2 }, "no second page after the throttle (\(requested))")

        // A reader far from the top is not paged.
        clock.now += .seconds(10)
        host.collection.contentOffset.y = host.collection.contentSize.height - host.collection.bounds.height
        host.window?.layoutIfNeeded()
        #expect(requested == 2)
        host.close()
    }

    @Test("the controller and its cells are freed with their screen")
    func controllerIsFreed() async throws {
        weak var weakController: TranscriptViewController?
        var host: Host? = try Host(items: Self.blocks(0..<40))
        weakController = host?.controller
        await host?.settle()
        host?.close()
        host = nil
        #expect(await eventually { weakController == nil }, "the transcript controller outlived its screen")
    }
}
