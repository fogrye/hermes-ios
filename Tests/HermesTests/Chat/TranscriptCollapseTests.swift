import HermesChat
import HermesCore
import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The streaming reasoning block that collapses into its "Thought for Ns" row, a tool group that folds, or any row that
/// gets shorter while the transcript follows the end (or while a reader reads elsewhere): the content must move in one step,
/// in one direction, and the reader's anchor must not move at all. Positions are read on every layout pass and on every
/// display link tick (the presentation layers), so a transient that lasts one frame fails.
@MainActor
@Suite("Transcript collapse while following", .serialized)
struct TranscriptCollapseTests {
    private static let insets = UIEdgeInsets(top: 116, left: 0, bottom: 134, right: 0)

    /// What one layout pass or one display link tick saw.
    struct Sample {
        enum Source { case layout, tick }
        var source: Source
        var offset: CGFloat
        /// Distance below the visible bottom edge (0 at the end).
        var distance: CGFloat
        /// Screen y (relative to the top of the screen) of the tops of the watched rows, nil when no cell shows them.
        var tops: [String: CGFloat]
    }

    @MainActor
    final class Host {
        let state = TranscriptScrollState()
        let controller: TranscriptViewController
        var window: UIWindow?
        var input: TranscriptInput
        var link: CADisplayLink?
        var linkTarget: LinkTarget?
        var samples: [Sample] = []
        var ticks = 0
        var watched: [String] = []
        var recording = false

        /// `grace`: how long the controller holds a collapse while following (the test moves it instead of racing it).
        init(items: [TranscriptCellItem], grace: Duration = .seconds(30)) throws {
            controller = Self.makeController(state: state, grace: grace)
            input = TranscriptInput(
                items: items, hasEarlier: false, sendCount: 0, sendKind: .message, replyStartID: nil, newestRequestRowID: nil,
                sideCardCount: 0, jump: nil, insets: TranscriptCollapseTests.insets,
                environment: TranscriptEnvironment(
                    openURL: OpenURLAction { _ in .discarded }, showToast: ShowToastAction(), markdownMedia: nil,
                    markdownFiles: nil, chatFiles: nil, canvasResolver: nil
                )
            )
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            self.window = window
            push()
            window.rootViewController = controller
            window.makeKeyAndVisible()
            let prior = controller.collectionView.didLayout
            controller.collectionView.didLayout = { [weak self] in
                prior?()
                self?.sample(.layout)
            }
        }

        static func makeController(state: TranscriptScrollState, grace: Duration) -> TranscriptViewController {
            TranscriptViewController(state: state, actions: actions(), pixel: 1.0 / 3, collapseGrace: grace)
        }

        static func actions() -> ChatRowActions {
            ChatRowActions(
                toggle: { _ in }, openAttachment: { _, _ in }, retryMessage: { _ in }, retryTurn: {}, editMessage: { _ in },
                regenerate: { _ in }, answerApproval: { _, _ in }, dismissSide: { _ in }, branchTurn: { _ in }, turnText: { _ in "" },
                showArtifacts: { _ in }, retrySide: { _ in }, answerClarify: { _, _ in },
                images: MediaImageLoader(dashboard: FakeDashboard())
            )
        }

        var collection: TranscriptCollectionView { controller.collectionView }

        func push() { controller.update(input, actions: Self.actions(), toggleTurn: { _ in }) }

        func update(_ items: [TranscriptCellItem]) {
            input.items = items
            push()
        }

        var distance: CGFloat {
            collection.contentSize.height + collection.adjustedContentInset.bottom
                - (collection.contentOffset.y + collection.bounds.height)
        }

        /// The finger drags the content by `delta` (positive reveals later content) and lets go.
        func drag(by delta: CGFloat) {
            collection.forcedDragging = true
            controller.scrollViewWillBeginDragging(collection)
            collection.contentOffset.y += delta
            collection.forcedDragging = false
            controller.scrollViewDidEndDragging(collection, willDecelerate: false)
        }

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

        func wait(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                window?.layoutIfNeeded()
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }

        /// Waits for `count` more display link ticks: a gap measured in frames, not in milliseconds a loaded machine stretches.
        func waitTicks(_ count: Int) async {
            let target = ticks + count
            _ = await wait { ticks >= target }
        }

        /// Samples every display link tick (the presentation layers) and every layout pass until `stop()`.
        func record(watching ids: [String]) {
            samples = []
            watched = ids
            recording = true
            sample(.layout)
            sample(.tick)
            let target = LinkTarget { [weak self] in self?.sample(.tick) }
            let link = CADisplayLink(target: target, selector: #selector(LinkTarget.tick))
            link.add(to: .main, forMode: .common)
            self.link = link
            linkTarget = target
        }

        func stop() {
            recording = false
            link?.invalidate()
            link = nil
            linkTarget = nil
        }

        private func sample(_ source: Sample.Source) {
            if source == .tick { ticks += 1 }
            guard recording else { return }
            let view = collection
            let offset = source == .tick ? (view.layer.presentation()?.bounds.origin.y ?? view.contentOffset.y) : view.contentOffset.y
            var tops: [String: CGFloat] = [:]
            for id in watched {
                switch source {
                case .layout:
                    if let frame = controller.layout.frame(of: id) { tops[id] = frame.minY - offset }
                case .tick:
                    for cell in view.visibleCells {
                        guard let path = view.indexPath(for: cell), path.item < input.items.count, input.items[path.item].id == id
                        else { continue }
                        // A cell that has not been committed yet has no presentation layer: nothing to say about it.
                        if let presentation = cell.layer.presentation() { tops[id] = presentation.frame.minY - offset }
                    }
                }
            }
            samples.append(Sample(source: source, offset: offset, distance: distance, tops: tops))
        }

        func close() {
            stop()
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }

        /// The positions row `id` went through, in order, with changes under half a point and repeats left out.
        func path(of id: String, _ source: Sample.Source) -> [CGFloat] {
            var path: [CGFloat] = []
            for sample in samples where sample.source == source {
                guard let top = sample.tops[id] else { continue }
                if let last = path.last, abs(last - top) < 0.5 { continue }
                path.append(top)
            }
            return path
        }
    }

    final class LinkTarget: NSObject {
        let onTick: () -> Void
        init(_ onTick: @escaping () -> Void) { self.onTick = onTick }
        @objc func tick() { onTick() }
    }

    // MARK: Items

    static func filler(_ count: Int) -> [TranscriptCellItem] {
        (0..<count).map { index in
            TranscriptCellItem(
                id: "m#\(index)", gap: 10,
                content: .block(
                    messageID: "m",
                    block: MarkdownParser.parse(
                        "Paragraph \(index). The migration finished without errors, the tests pass and the follow-up work is listed in the pull request description."
                    ).first,
                    isStreaming: false, isLast: false, fadesIn: false
                )
            )
        }
    }

    static func row(_ row: ChatRow, animatesIn: Bool = false) -> TranscriptCellItem {
        TranscriptCellItem(
            id: row.id, gap: 16,
            content: .row(row, expansion: [], isAnswering: false, offersRetry: false, animatesIn: animatesIn, canRewind: false)
        )
    }

    static let user = row(.user(UserMessage(id: "u1", text: "Run the checks and tell me what failed.")))

    static func status() -> TranscriptCellItem {
        TranscriptCellItem(
            id: TranscriptCellItem.statusID, gap: TranscriptEntry.rowGap,
            content: .status(text: "Thinking", startedAt: nil, indicator: .off)
        )
    }

    /// Fixed, so a row that is rebuilt equals the one it was built from.
    static let started = Date(timeIntervalSince1970: 1_000_000)

    /// The reasoning row the way the mock provider streams it: a line at a time (`lines` of three), streaming or sealed.
    static func thought(lines: Int, streaming: Bool) -> TranscriptCellItem {
        let all = ["Checking the workspace first.", "Then thinking about the next command.", "Running it now."]
        return row(
            .reasoning(ReasoningBlock(
                id: "think", text: all.prefix(lines).joined(separator: "\n"), isStreaming: streaming,
                startedAt: streaming ? Self.started : nil, duration: streaming ? nil : 2.4
            )),
            animatesIn: true
        )
    }

    static func tool(_ status: ToolActivity.Status = .running) -> TranscriptCellItem {
        tools([("t1", status)])
    }

    /// A run of tool calls as one row (more than two fold behind a summary).
    static func tools(_ calls: [(String, ToolActivity.Status)]) -> TranscriptCellItem {
        row(
            .tools(id: "tools-t1", calls.map {
                ToolActivity(
                    id: $0.0, name: "terminal", context: "echo \($0.0)",
                    arguments: .object(["command": .string("echo \($0.0)")]), status: $0.1
                )
            }),
            animatesIn: true
        )
    }

    static func reply(
        streaming: Bool = true, text: String = "Two checks failed: the retry test and the lint step. I fixed both."
    ) -> TranscriptCellItem {
        TranscriptCellItem(
            id: "r1#0", gap: 16,
            content: .block(
                messageID: "r1", block: MarkdownParser.parse(text).first, isStreaming: streaming, isLast: true, fadesIn: true
            )
        )
    }

    // MARK: Checks

    /// `path` goes one way only (every step has the sign of the first): no down and up again.
    static func isOneWay(_ path: [CGFloat]) -> Bool {
        let steps = zip(path, path.dropFirst()).map { $1 - $0 }
        guard let first = steps.first else { return true }
        return steps.allSatisfy { $0 * first > 0 }
    }

    private func describe(_ path: [CGFloat]) -> String {
        path.map { String(format: "%.1f", $0) }.joined(separator: " → ")
    }

    /// A chat of `base` rows, sent into: the user message, a streaming reasoning block of three lines. Returns the host at rest,
    /// following the end (`keyboard`: with the keyboard up).
    private func streamingThought(base: [TranscriptCellItem], grace: Duration = .seconds(30), keyboard: Bool = false) async throws -> Host {
        let host = try Host(items: base, grace: grace)
        await host.settle()
        if keyboard {
            host.input.insets.bottom += 300
            host.push()
            await host.settle()
        }
        host.input.sendCount = 1
        host.update(base + [Self.user])
        await host.settle()
        for lines in 1...3 {
            host.update(base + [Self.user, Self.thought(lines: lines, streaming: true)])
            await host.settle()
        }
        try #require(host.state.isFollowing)
        return host
    }

    /// The turn's rows when the model starts a tool call: the reasoning ends (its preview collapses into "Thought for 2s")
    /// and the tool row joins.
    private func toolStarted(_ base: [TranscriptCellItem]) -> [TranscriptCellItem] {
        base + [Self.user, Self.thought(lines: 3, streaming: false), Self.tool(.running)]
    }

    /// A moment later the tool has finished and nothing else shows progress: the status line joins.
    private func toolFinished(_ base: [TranscriptCellItem]) -> [TranscriptCellItem] {
        base + [Self.user, Self.thought(lines: 3, streaming: false), Self.tool(.succeeded), Self.status()]
    }

    private static let watched = ["m#8", "u1", "think", "tools-t1", TranscriptCellItem.statusID]

    private func height(_ host: Host, _ id: String) -> CGFloat? { host.controller.layout.frame(of: id)?.height }

    /// The collapse, then the next update `gap` display frames later: the user message goes once and one way.
    private func expectOneStep(base: [TranscriptCellItem], keyboard: Bool = false, gap: Int = 3) async throws {
        let host = try await streamingThought(base: base, keyboard: keyboard)
        host.record(watching: Self.watched)
        host.update(toolStarted(base))
        await host.waitTicks(gap)
        host.update(toolFinished(base))
        await host.settle()
        host.stop()
        let layoutPath = host.path(of: "u1", .layout)
        let tickPath = host.path(of: "u1", .tick)
        #expect(Self.isOneWay(layoutPath), "the user message went \(describe(layoutPath)) over the layout passes")
        #expect(Self.isOneWay(tickPath), "the user message went \(describe(tickPath)) over the display frames")
        #expect(tickPath.count <= 2, "the user message took \(tickPath.count) positions: \(describe(tickPath))")
        #expect(abs(host.distance) < 1, "the end is \(host.distance) pt away")
        host.close()
    }

    @Test("a collapse and the status line right after it move the content once, not down and up again")
    func collapseThenStatusMovesOnce() async throws {
        try await expectOneStep(base: Self.filler(9))
    }

    @Test("the same with the keyboard up")
    func collapseThenStatusWithTheKeyboard() async throws {
        try await expectOneStep(base: Self.filler(9), keyboard: true)
    }

    @Test("the same in a chat shorter than the screen, whose rows sit at the bottom")
    func collapseInAShortChat() async throws {
        try await expectOneStep(base: [])
    }

    @Test("a collapse that nothing follows is applied after the grace, in one step, and the end stays")
    func aLoneCollapseLands() async throws {
        let base = Self.filler(9)
        let host = try await streamingThought(base: base, grace: .milliseconds(120))
        let before = try #require(height(host, "think"))
        host.record(watching: Self.watched)
        host.update(toolStarted(base))
        #expect(height(host, "think") == before, "the collapse was applied at once")
        #expect(height(host, "tools-t1") == nil, "the tool row joined at once")
        #expect(await host.wait { (height(host, "think") ?? before) < before - 30 }, "the held collapse never landed")
        await host.settle()
        host.stop()
        let tickPath = host.path(of: "u1", .tick)
        #expect(Self.isOneWay(tickPath) && tickPath.count == 2, "the user message went \(describe(tickPath))")
        #expect(abs(host.distance) < 1, "the end is \(host.distance) pt away")
        host.close()
    }

    @Test("text that grows is never held: streamed reasoning and the reply's blocks apply at once")
    func growthIsNotHeld() async throws {
        let base = Self.filler(9)
        let host = try await streamingThought(base: base, grace: .seconds(30))
        let before = try #require(height(host, "think"))
        host.update(base + [Self.user, Self.thought(lines: 3, streaming: true), Self.status()])
        #expect(height(host, TranscriptCellItem.statusID) != nil, "a row that joins was held")
        // The reasoning ends as the reply begins: the reply's text is what joins, and it is applied with the collapse.
        host.update(base + [Self.user, Self.thought(lines: 3, streaming: false), Self.reply()])
        #expect((height(host, "think") ?? before) < before - 30, "the collapse next to the reply's first block was held")
        #expect(height(host, "r1#0") != nil)
        await host.settle()
        #expect(abs(host.distance) < 1)
        host.close()
    }

    @Test("a tool group that folds while following is held the same way and moves the content once")
    func foldingToolGroup() async throws {
        let base = Self.filler(9)
        let two: [(String, ToolActivity.Status)] = [("t1", .succeeded), ("t2", .succeeded)]
        let three = two + [("t3", .running)]
        let thought = Self.thought(lines: 3, streaming: false)
        let host = try Host(items: base, grace: .seconds(30))
        await host.settle()
        host.input.sendCount = 1
        host.update(base + [Self.user, thought, Self.tools(two)])
        await host.settle()
        let open = try #require(height(host, "tools-t1"))
        host.record(watching: Self.watched)
        host.update(base + [Self.user, thought, Self.tools(three)])
        #expect(height(host, "tools-t1") == open, "the fold was applied at once")
        await host.waitTicks(3)
        host.update(base + [Self.user, thought, Self.tools(three), Self.status()])
        // The fold (two 48 pt cards into one header) is deeper than the status line that joins it, so the update is still a net
        // collapse and stays held, now with the status line in it: the grace ends it in one step (the test ends it instead of waiting).
        host.controller.flushHold()
        #expect(height(host, TranscriptCellItem.statusID) != nil, "the status line did not land with the fold")
        await host.settle()
        host.stop()
        #expect((height(host, "tools-t1") ?? open) < open - 10, "the group did not fold")
        let tickPath = host.path(of: "u1", .tick)
        #expect(Self.isOneWay(tickPath), "the user message went \(describe(tickPath))")
        #expect(abs(host.distance) < 1, "the end is \(host.distance) pt away")
        host.close()
    }

    @Test("a collapse that is undone before the grace ends changes nothing")
    func anUndoneCollapseIsDropped() async throws {
        let base = Self.filler(9)
        let host = try await streamingThought(base: base, grace: .milliseconds(150))
        host.record(watching: Self.watched)
        host.update(toolStarted(base))
        host.update(base + [Self.user, Self.thought(lines: 3, streaming: true)])
        try? await Task.sleep(for: .milliseconds(400))
        await host.settle()
        host.stop()
        #expect(host.path(of: "u1", .tick).count == 1, "the user message moved: \(describe(host.path(of: "u1", .tick)))")
        #expect(height(host, "tools-t1") == nil, "the held update was applied after all")
        host.close()
    }

    @Test("a reader who scrolled up keeps their place through the collapse, which is not held")
    func aReaderIsNotMoved() async throws {
        let base = Self.filler(40)
        let host = try await streamingThought(base: base)
        host.drag(by: -60)
        await host.settle()
        try #require(!host.state.isFollowing)
        let before = try #require(height(host, "think"))
        host.record(watching: Self.watched + ["m#38", "m#39"])
        host.update(toolStarted(base))
        #expect((height(host, "think") ?? before) < before - 30, "the collapse was held for a reader who is not following")
        await host.waitTicks(3)
        host.update(toolFinished(base))
        await host.settle()
        host.stop()
        for id in ["u1", "m#38", "m#39"] {
            for source in [Sample.Source.layout, .tick] {
                let path = host.path(of: id, source)
                #expect(path.count <= 1, "\(id) moved under the reader: \(describe(path))")
            }
        }
        host.close()
    }

    @Test("a collapse that is held when the reader scrolls away lands without moving what they look at")
    func scrollingAwayDuringTheHold() async throws {
        let base = Self.filler(40)
        let host = try await streamingThought(base: base)
        host.update(toolStarted(base))
        host.drag(by: -60)
        try #require(!host.state.isFollowing)
        await host.waitTicks(2)
        host.record(watching: ["m#38", "m#39", "u1"])
        #expect(height(host, "tools-t1") == nil, "the collapse was applied before the grace")
        host.controller.flushHold()
        #expect(height(host, "tools-t1") != nil, "the held collapse never landed")
        await host.settle()
        host.stop()
        for id in ["u1", "m#38", "m#39"] {
            let path = host.path(of: id, .tick)
            #expect(path.count <= 1, "\(id) moved under the reader: \(describe(path))")
        }
        host.close()
    }

    @Test("a rewound turn (Regenerate, Edit & Resend) replaces the old rows at once, whatever it does to the height")
    func aRewindIsNotHeld() async throws {
        let base = Self.filler(9)
        let finished = base + [Self.user, Self.thought(lines: 3, streaming: false), Self.tool(.succeeded), Self.reply(streaming: false)]
        let host = try Host(items: finished)
        await host.settle()
        host.input.sendCount = 1
        host.update(base + [Self.user, Self.status()])
        #expect(height(host, "think") == nil, "the old turn was still there")
        #expect(height(host, TranscriptCellItem.statusID) != nil, "the new turn's status line was held")
        await host.settle()
        #expect(abs(host.distance) < 1)
        host.close()
    }

    @Test("a send while following never moves the content down: the message, the status line and the lost action row land in one update")
    func aSendOnlyMovesUp() async throws {
        let base = Self.filler(9)
        let actions = Self.row(.turn(TurnActions(id: "r1", itemID: "r1#0", isLast: true)))
        let finished = base + [Self.reply(streaming: false), actions]
        let host = try Host(items: finished)
        await host.settle()
        try #require(host.state.isFollowing)
        host.record(watching: ["u1", TranscriptCellItem.statusID])
        host.input.sendCount = 1
        host.update(base + [Self.reply(streaming: false), Self.user, Self.status()])
        await host.waitTicks(3)
        // The server's turn announces itself: the same row, nothing moves.
        host.update(base + [Self.reply(streaming: false), Self.user, Self.status()])
        await host.settle()
        host.stop()
        // A layout pass reads the model's offset, which already has its new value; a display link tick reads the presentation
        // layer, which shows it only after Core Animation committed the pass, so on a loaded machine a tick can still show the
        // old offset after a layout pass saw the new one (CI: 124 → 71.67, the offset before the send, in two runs of four).
        // Each source is judged on its own path, as `aReaderIsNotMoved` does; the ticks are what the reader sees.
        for source in [Sample.Source.layout, .tick] {
            let offsets = host.samples.filter { $0.source == source }.map(\.offset)
            for (before, after) in zip(offsets, offsets.dropFirst()) {
                #expect(after >= before - 0.01, "the content moved down (\(source)): \(before) → \(after)")
            }
        }
        #expect(abs(host.distance) < 1, "the end is followed")
        host.close()
    }
}

/// The rule behind the hold and the rows it looks at.
@Suite("Collapse hold rule")
struct CollapseHoldRuleTests {
    @Test("only a followed end at rest that gets shorter holds an update")
    func holdsOnlyWhenFollowingAtRestAndShorter() {
        #expect(ChatFollowRule.holdsCollapse(isFollowing: true, phase: .idle, netChange: -26))
        #expect(!ChatFollowRule.holdsCollapse(isFollowing: true, phase: .idle, netChange: 8))
        #expect(!ChatFollowRule.holdsCollapse(isFollowing: true, phase: .idle, netChange: 0))
        #expect(!ChatFollowRule.holdsCollapse(isFollowing: true, phase: .idle, netChange: -0.3))
        #expect(!ChatFollowRule.holdsCollapse(isFollowing: false, phase: .idle, netChange: -26))
        for phase in [ScrollPhase.interacting, .decelerating, .animating, .tracking] {
            #expect(!ChatFollowRule.holdsCollapse(isFollowing: true, phase: phase, netChange: -26))
        }
    }

    @Test("the grace is short enough to read as immediate")
    func graceIsShort() {
        #expect(ChatFollowRule.collapseGrace <= .milliseconds(200))
        #expect(ChatFollowRule.collapseGrace >= .milliseconds(100))
    }

    @Test("streamed text never counts as shortening, a reasoning block that ends and a changed tool group do")
    @MainActor
    func rowsThatMayShorten() {
        let streaming = TranscriptCollapseTests.thought(lines: 2, streaming: true)
        let more = TranscriptCollapseTests.thought(lines: 3, streaming: true)
        let sealed = TranscriptCollapseTests.thought(lines: 3, streaming: false)
        #expect(!streaming.mayShorten(to: more), "reasoning that is still streaming only grows")
        #expect(streaming.mayShorten(to: sealed), "reasoning that ends collapses")
        #expect(!TranscriptCollapseTests.status().mayShorten(to: TranscriptCollapseTests.status()))
        let block = TranscriptCollapseTests.reply()
        #expect(!block.mayShorten(to: TranscriptCollapseTests.reply(streaming: false)))
        let two = TranscriptCollapseTests.tools([("t1", .succeeded), ("t2", .succeeded)])
        let three = TranscriptCollapseTests.tools([("t1", .succeeded), ("t2", .succeeded), ("t3", .running)])
        #expect(two.mayShorten(to: three), "a group that gains a call may fold")
    }
}
