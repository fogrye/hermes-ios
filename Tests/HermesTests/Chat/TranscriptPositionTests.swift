// swiftlint:disable line_length multiline_parameters - scripted fixtures and expectations spell out whole values
import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A transcript that is left in the middle opens on the same row, at the same place on screen, in its first frame: the
/// controller's save and restore (hosted in a real window), with the keyboard up and down, a changed type size, the server's
/// copy arriving (rows above and below), a row that went away, and the pure arithmetic behind it.
@MainActor
@Suite("Transcript reading position", .serialized)
struct TranscriptPositionTests {
    private static let insets = UIEdgeInsets(top: 116, left: 0, bottom: 134, right: 0)

    @MainActor
    private final class Host {
        let state = TranscriptScrollState()
        let controller: TranscriptViewController
        var window: UIWindow?
        var input: TranscriptInput
        /// What the screen was told to keep, and how often the first layout said it had used the position it was given.
        var saved: [TranscriptPosition] = []
        var consumed = 0
        /// What the transcript said of the last row being in front of the reader.
        var signals: [EndSignal] = []

        init(
            items: [TranscriptCellItem], restore: TranscriptPosition? = nil, bottomInset: CGFloat? = nil,
            contentSize: UIContentSizeCategory? = nil, stable: @escaping (String) -> Bool = { _ in true }
        ) throws {
            controller = TranscriptViewController(state: state, actions: Self.actions(), pixel: 1.0 / 3)
            var insets = TranscriptPositionTests.insets
            if let bottomInset { insets.bottom = bottomInset }
            input = TranscriptInput(
                items: items, hasEarlier: false, sendCount: 0, sendKind: .message, replyStartID: nil, newestRequestRowID: nil,
                sideCardCount: 0, jump: nil, insets: insets,
                environment: TranscriptEnvironment(
                    openURL: OpenURLAction { _ in .discarded }, showToast: ShowToastAction(), markdownMedia: nil,
                    markdownFiles: nil, chatFiles: nil, canvasResolver: nil
                ),
                restore: restore
            )
            controller.savePosition = { [weak self] in self?.saved.append($0) }
            controller.endSignal = { [weak self] in self?.signals.append($0) }
            controller.consumeRestore = { [weak self] in self?.consumed += 1 }
            controller.isStableID = stable
            if let contentSize { controller.traitOverrides.preferredContentSizeCategory = contentSize }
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

        var collection: UICollectionView { controller.collectionView }

        var visibleTop: CGFloat { collection.contentOffset.y + collection.adjustedContentInset.top }

        /// Where the top of `id` is, relative to the top of what the reader sees.
        func screenY(_ id: String) -> CGFloat? {
            controller.layout.frame(of: id).map { $0.minY - visibleTop }
        }

        /// The id of the entry at the top of what the reader sees.
        var firstVisibleID: String? {
            controller.layout.firstIndex(reaching: visibleTop).flatMap { index in
                controller.layout.metrics.ids.indices.contains(index) ? controller.layout.metrics.ids[index] : nil
            }
        }

        var distance: CGFloat {
            collection.contentSize.height + collection.adjustedContentInset.bottom - (collection.contentOffset.y + collection.bounds.height)
        }

        func update(_ items: [TranscriptCellItem]) {
            input.items = items
            push()
        }

        func push() {
            controller.update(input, actions: Self.actions(), toggleTurn: { _ in })
        }

        /// The finger drags the content by `delta` (positive reveals later content) and lets go.
        func drag(by delta: CGFloat) {
            let view = controller.collectionView!
            view.forcedDragging = true
            controller.scrollViewWillBeginDragging(view)
            view.contentOffset.y += delta
            view.forcedDragging = false
            controller.scrollViewDidEndDragging(view, willDecelerate: false)
        }

        func settle() async {
            let deadline = ContinuousClock.now + .seconds(5)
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

        /// Polls `condition` until it holds or the timeout passes (the window is laid out between the checks).
        func wait(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                window?.layoutIfNeeded()
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(30))
            }
            return condition()
        }

        func close() {
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }
    }

    /// A row of the transcript: a persisted id the way a chat has them (`row-12#0`), of a height that varies with the text.
    private static func row(_ index: Int) -> TranscriptCellItem {
        let text = String(repeating: "Paragraph \(index). The migration finished without errors and the tests pass. ", count: 1 + index % 3)
        return TranscriptCellItem(
            id: "row-\(index)#0", gap: 10,
            content: .block(messageID: "row-\(index)", block: MarkdownParser.parse(text).first, isStreaming: false, isLast: false, fadesIn: false)
        )
    }

    private static func rows(_ range: Range<Int>) -> [TranscriptCellItem] { range.map(row) }

    /// A host whose reader has scrolled to the middle, and where it was: the position the screen would have saved.
    private func leaveInTheMiddle(
        count: Int = 200, scroll: CGFloat = -3000, bottomInset: CGFloat? = nil
    ) async throws -> TranscriptPosition {
        let host = try Host(items: Self.rows(0..<count), bottomInset: bottomInset, stable: ChatViewModel.isStablePositionID)
        await host.settle()
        host.drag(by: scroll)
        await host.settle()
        let position = try #require(host.controller.currentPosition())
        host.close()
        return position
    }

    // MARK: Saving

    @Test("the reader's place is the row at the top of the screen and the rows before it, with where each one's top is")
    func savesTheRowAtTheTop() async throws {
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        host.drag(by: -3000)
        await host.settle()
        let position = try #require(host.controller.currentPosition())
        #expect(!position.isAtEnd)
        #expect(position.anchors.count == TranscriptPosition.depth)
        let first = try #require(position.anchors.first)
        #expect(first.id == host.firstVisibleID)
        #expect(abs(first.offset - Double(try #require(host.screenY(first.id)))) < 0.5)
        // The rows before it, nearest first, each above the one after.
        let offsets = position.anchors.map(\.offset)
        #expect(offsets == offsets.sorted(by: >))
        let indices = position.anchors.compactMap { $0.id.dropFirst(4).split(separator: "#").first.flatMap { Int($0) } }
        #expect(indices == (0..<TranscriptPosition.depth).map { indices[0] - $0 })
        #expect(position.lastID == "row-199#0")
        #expect(host.saved.last.map { !$0.isAtEnd } == true, "a scroll that came to rest told the screen")
        host.close()
    }

    @Test("a reader at the end has no place to come back to, and the newest row is what they saw last")
    func atTheEnd() async throws {
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        let position = try #require(host.controller.currentPosition())
        #expect(position.isAtEnd)
        #expect(position.lastID == "row-199#0")
        host.close()
    }

    // MARK: The end in front of the reader

    @Test("the end is reported when the last row is on screen, and again each time the reader leaves it or comes back")
    func reportsTheEnd() async throws {
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        #expect(host.signals == [.visible], "a chat opened at its end has its last row in front of the reader")

        host.drag(by: -3000)
        await host.settle()
        #expect(host.signals == [.visible, .hidden], "scrolled up: not in sight")

        host.drag(by: 6000)
        await host.settle()
        #expect(host.signals == [.visible, .hidden, .visible], "scrolled back to the end")
        host.close()
    }

    @Test("a chat opened in the middle has no end in front of the reader until they get there (the opening may touch it for a layout pass)")
    func silentInTheMiddle() async throws {
        let position = try await leaveInTheMiddle()
        let host = try Host(items: Self.rows(0..<200), restore: position, stable: ChatViewModel.isStablePositionID)
        await host.settle()
        #expect(host.signals.last != .visible, "the last row is not on screen")
        host.drag(by: 20_000)
        await host.settle()
        #expect(host.signals.last == .visible)
        host.close()
    }

    @Test("rows that arrive while the end is in front of the reader are followed there: it stays in sight")
    func followedRowsKeepTheEnd() async throws {
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        host.update(Self.rows(0..<203))
        await host.settle()
        #expect(host.signals.last == .visible && abs(host.distance) < 1)
        #expect(!host.signals.contains(.left))
        host.close()
    }

    @Test("leaving the screen or the app says so, and coming back reports the end again")
    func leavingAndReturning() async throws {
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        host.controller.viewWillDisappear(false)
        #expect(host.signals == [.visible, .left])
        host.controller.viewDidAppear(false)
        #expect(host.signals == [.visible, .left, .visible])

        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        #expect(host.signals.suffix(1) == [.left])
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect(host.signals.suffix(1) == [.visible])
        host.close()
    }

    @Test("a row that will not be there next time is never a place: the status line, a request card, a message on its way")
    func unstableRowsAreSkipped() {
        let ids = ["row-1#0", "row-2#0", "request-9", "transcript.status"]
        let frames: [String: CGRect] = Dictionary(uniqueKeysWithValues: ids.enumerated().map {
            ($1, CGRect(x: 0, y: CGFloat($0) * 100, width: 400, height: 90))
        })
        let anchors = TranscriptRestore.anchors(
            ids: ids, first: 3, visibleTop: 310, isStable: ChatViewModel.isStablePositionID, frame: { frames[$0] }
        )
        #expect(anchors.map(\.id) == ["row-2#0", "row-1#0"], "the first stable row at or before the top of the screen, then the one before")
        #expect(anchors.map(\.offset) == [-210, -310])
        #expect(TranscriptRestore.anchors(ids: ["request-1"], first: 0, visibleTop: 0, isStable: ChatViewModel.isStablePositionID, frame: { _ in .zero }).isEmpty)
        #expect(ChatViewModel.isStablePositionID("row-12") && ChatViewModel.isStablePositionID("row-12#3"))
        #expect(ChatViewModel.isStablePositionID("tools-tool-abc") && ChatViewModel.isStablePositionID("row-12-reasoning"))
        #expect(!ChatViewModel.isStablePositionID("transcript.status") && !ChatViewModel.isStablePositionID("local-1"))
        #expect(!ChatViewModel.isStablePositionID("request-5") && !ChatViewModel.isStablePositionID("live-assistant"))
    }

    @Test("the arithmetic puts the first remembered row that is still there back, and keeps a row that shrank on screen")
    func targetArithmetic() throws {
        let frames = [
            "b": CGRect(x: 0, y: 1_000, width: 400, height: 80),
            "a": CGRect(x: 0, y: 900, width: 400, height: 60),
        ]
        let position = TranscriptPosition(
            anchors: [.init(id: "gone", offset: 10), .init(id: "b", offset: -30), .init(id: "a", offset: -140)], lastID: nil
        )
        // The row at the top went away: the nearest earlier row is where the view lands, at the place it had.
        let landed = TranscriptRestore.target(for: position, topInset: 100, frame: { frames[$0] })
        #expect(landed == TranscriptRestore.Target(id: "b", offset: -30, saved: -30, contentOffset: 1_000 + 30 - 100))
        // Its row is shorter now than the part that was above the screen: at least `minimumVisible` of it shows.
        let shrunk = TranscriptPosition(anchors: [.init(id: "b", offset: -300)], lastID: nil)
        let kept = try #require(TranscriptRestore.target(for: shrunk, topInset: 0, frame: { frames[$0] }))
        #expect(kept.offset == -(80 - TranscriptRestore.minimumVisible) && kept.contentOffset == 1_000 + (80 - TranscriptRestore.minimumVisible))
        // The row has the height it was saved with: it goes back exactly where it was, though only a sliver of it showed.
        let sliver = TranscriptPosition(anchors: [.init(id: "b", offset: -70, height: 80)], lastID: nil)
        #expect(try #require(TranscriptRestore.target(for: sliver, topInset: 0, frame: { frames[$0] })).offset == -70)
        // It is shorter now than it was (saved at 120): the rule for a shrunk row applies.
        let taller = TranscriptPosition(anchors: [.init(id: "b", offset: -70, height: 120)], lastID: nil)
        #expect(try #require(TranscriptRestore.target(for: taller, topInset: 0, frame: { frames[$0] })).offset == -(80 - TranscriptRestore.minimumVisible))
        #expect(TranscriptRestore.target(for: TranscriptPosition(anchors: [.init(id: "x", offset: 0)], lastID: nil), topInset: 0, frame: { frames[$0] }) == nil)
    }

    // MARK: Restoring

    @Test("a chat opens on the row it was left at, at the same place on screen, in its first frame and for as long as it settles")
    func opensOnTheSavedRow() async throws {
        let position = try await leaveInTheMiddle()
        let anchor = try #require(position.anchors.first)
        let host = try Host(items: Self.rows(0..<200), restore: position, stable: ChatViewModel.isStablePositionID)

        // The first frame, before anything has been awaited.
        host.window?.layoutIfNeeded()
        let first = try #require(host.screenY(anchor.id))
        #expect(abs(first - anchor.offset) < 0.5, "the first frame has the row at y=\(first), it was left at \(anchor.offset)")
        #expect(!host.state.isFollowing, "nothing follows the end")
        #expect(host.state.hasContentBelow, "the jump button is there from the first frame")
        #expect(host.distance > 1_000)

        // Rows measured as they come into view must not move what the reader sees.
        var worst: CGFloat = 0
        for _ in 0..<25 {
            try? await Task.sleep(for: .milliseconds(20))
            host.window?.layoutIfNeeded()
            worst = max(worst, abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset))
        }
        #expect(worst < 0.5, "the row moved by \(worst) pt while the rows around it were measured")
        await host.settle()
        #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 0.5)
        #expect(host.consumed == 1, "the screen is told the position was used, once")
        host.close()
    }

    @Test("a restored chat keeps its place with the keyboard up and down, and a place saved with the keyboard up opens right with it down")
    func keyboard() async throws {
        let position = try await leaveInTheMiddle()
        let anchor = try #require(position.anchors.first)
        // Saved with the composer alone, opened with the keyboard up, then it leaves and comes back.
        let host = try Host(items: Self.rows(0..<200), restore: position, bottomInset: 134 + 300, stable: ChatViewModel.isStablePositionID)
        await host.settle()
        #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 0.5)
        let bottoms: [CGFloat] = [134, 134 + 300, 134]
        for bottom in bottoms {
            host.input.insets.bottom = bottom
            host.push()
            await host.settle()
            #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 0.5, "the keyboard moved the row (inset \(bottom))")
            #expect(!host.state.isFollowing)
        }
        host.close()
    }

    @Test("a place saved with the keyboard up opens exactly right with the keyboard up or down")
    func savedWithTheKeyboardUp() async throws {
        let position = try await leaveInTheMiddle(bottomInset: 134 + 300)
        let anchor = try #require(position.anchors.first)
        for bottom: CGFloat in [134, 134 + 300] {
            let host = try Host(items: Self.rows(0..<200), restore: position, bottomInset: bottom, stable: ChatViewModel.isStablePositionID)
            host.window?.layoutIfNeeded()
            let first = try #require(host.screenY(anchor.id))
            #expect(abs(first - anchor.offset) < 0.01, "the first frame has the row \(first - anchor.offset) pt off (inset \(bottom))")
            await host.settle()
            let settled = try #require(host.screenY(anchor.id))
            #expect(abs(settled - anchor.offset) < 0.01, "settled \(settled - anchor.offset) pt off (inset \(bottom))")
            host.close()
        }
    }

    @Test("the keyboard rising or falling while the chat opens never moves the restored row")
    func keyboardDuringTheOpening() async throws {
        let position = try await leaveInTheMiddle()
        let anchor = try #require(position.anchors.first)
        let steps: [(from: CGFloat, to: [CGFloat])] = [
            (134, [134 + 120, 134 + 300]),  // rises in steps while the rows are measured
            (134 + 300, [134 + 180, 134]),  // falls in steps
        ]
        for step in steps {
            let host = try Host(items: Self.rows(0..<200), restore: position, bottomInset: step.from, stable: ChatViewModel.isStablePositionID)
            var worst: CGFloat = 0
            for bottom in step.to {
                host.input.insets.bottom = bottom
                host.push()
                try? await Task.sleep(for: .milliseconds(25))
                host.window?.layoutIfNeeded()
                worst = max(worst, abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset))
            }
            await host.settle()
            worst = max(worst, abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset))
            #expect(worst < 0.01, "the row moved \(worst) pt while the keyboard moved (from \(step.from))")
            #expect(!host.state.isFollowing)
            host.close()
        }
    }

    @Test("a type size that changed since the place was saved still lands on the same row at the same place")
    func dynamicType() async throws {
        let position = try await leaveInTheMiddle()
        let anchor = try #require(position.anchors.first)
        let host = try Host(
            items: Self.rows(0..<200), restore: position, contentSize: .accessibilityExtraLarge, stable: ChatViewModel.isStablePositionID
        )
        await host.settle()
        #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 1, "the row is not where it was left")
        #expect(host.firstVisibleID == anchor.id)

        host.close()
    }

    @Test("the server's copy arriving, with older rows above and newer ones below, leaves the restored row where it was")
    func reconcileKeepsThePlace() async throws {
        let position = try await leaveInTheMiddle()
        let anchor = try #require(position.anchors.first)
        let host = try Host(items: Self.rows(40..<200), restore: position, stable: ChatViewModel.isStablePositionID)
        await host.settle()
        #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 0.5)

        // Newer rows below (the chat went on while the reader was away).
        host.update(Self.rows(40..<230))
        await host.settle()
        #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 0.5, "new rows below moved the reader")
        #expect(!host.state.isFollowing)

        // Older rows above (the full history after a cached tail).
        host.update(Self.rows(0..<230))
        await host.settle()
        #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 0.5, "older rows above moved the reader")

        // A row above that changed its text.
        var changed = Self.rows(0..<230)
        changed[10] = TranscriptCellItem(
            id: "row-10#0", gap: 10,
            content: .block(
                messageID: "row-10", block: MarkdownParser.parse(String(repeating: "Edited text of a row far above. ", count: 30)).first,
                isStreaming: false, isLast: false, fadesIn: false
            )
        )
        host.update(changed)
        await host.settle()
        #expect(abs((host.screenY(anchor.id) ?? .infinity) - anchor.offset) < 0.5, "a taller row above moved the reader")
        host.close()
    }

    @Test("a row that is gone falls back to the nearest earlier one, and with none of them left the chat opens at its end")
    func missingAnchor() async throws {
        let position = try await leaveInTheMiddle()
        let nearest = position.anchors[2]

        // The row at the top and the one before it are gone: the third is where the view lands, at the place it had.
        let remaining = Self.rows(0..<200).filter { item in
            !position.anchors.prefix(2).map(\.id).contains(item.id)
        }
        let host = try Host(items: remaining, restore: position, stable: ChatViewModel.isStablePositionID)
        await host.settle()
        let height = try #require(host.controller.layout.frame(of: nearest.id)).height
        let expected = TranscriptRestore.place(saved: CGFloat(nearest.offset), savedHeight: nearest.height.map { CGFloat($0) }, height: height)
        // A row far above the screen is only estimated here, so the rule for a row that got shorter may apply to it.
        #expect(abs(try #require(host.screenY(nearest.id)) - expected) < 1, "the nearest earlier row is at y=\(host.screenY(nearest.id) ?? 0), expected \(expected) (saved \(nearest.offset), height \(height))")
        #expect(!host.state.isFollowing)
        host.close()

        // None of them is there: the end, following it, as a chat that was never left in the middle.
        let ids = Set(position.anchors.map(\.id))
        let none = try Host(items: Self.rows(0..<200).filter { !ids.contains($0.id) }, restore: position, stable: ChatViewModel.isStablePositionID)
        await none.settle()
        #expect(abs(none.distance) < 1, "the view is \(none.distance) pt short of the end")
        #expect(none.state.isFollowing && !none.state.hasContentBelow)
        #expect(none.consumed == 1)
        none.close()
    }

    @Test("a chat that fits the screen opens at its end whatever it was given, and resting within the margin of the end is the end")
    func nearTheEnd() async throws {
        let short = try Host(
            items: Self.rows(0..<2), restore: TranscriptPosition(anchors: [.init(id: "row-0#0", offset: 30)], lastID: "row-1#0"),
            stable: ChatViewModel.isStablePositionID
        )
        await short.settle()
        #expect(short.state.isFollowing && abs(short.distance) < 1)
        short.close()

        // Resting within the margin of the end is the end: nothing to come back to.
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        host.drag(by: -5)
        #expect(try #require(host.controller.currentPosition()).isAtEnd)
        host.close()
    }

    @Test("a position that comes after the first layout is not used: the reader's own scrolling is never undone")
    func restoreIsOnlyForTheFirstLayout() async throws {
        let position = try await leaveInTheMiddle()
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        let offset = host.collection.contentOffset.y
        host.input.restore = position
        host.push()
        await host.settle()
        #expect(host.collection.contentOffset.y == offset)
        #expect(host.state.isFollowing)
        host.close()
    }

    // MARK: Content that arrived while the reader was away

    @Test("content below a restored place dots the jump button once, and reaching the end takes the dot away")
    func unreadBelow() async throws {
        let position = try await leaveInTheMiddle()
        let host = try Host(items: Self.rows(0..<200), restore: position, stable: ChatViewModel.isStablePositionID)
        await host.settle()
        #expect(!host.state.hasNewCard)
        host.update(Self.rows(0..<210))
        host.input.unreadBelow = true
        host.push()
        await host.settle()
        #expect(host.state.hasNewCard, "something arrived below the place the reader returned to")
        #expect(host.state.hasContentBelow && !host.state.isFollowing)

        host.state.jumpToBottom()
        await host.settle()
        #expect(!host.state.hasNewCard, "at the end the dot is gone")
        #expect(host.signals.last == .visible, "and the chat is told the same moment: the list's dot goes out with it")
        host.close()
    }

    @Test("a reader who is at the end gets no dot for content that is there")
    func noDotAtTheEnd() async throws {
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        host.input.unreadBelow = true
        host.push()
        await host.settle()
        #expect(!host.state.hasNewCard)
        host.close()
    }

    // MARK: Rotation

    @Test("rotating while scrolled up and then jumping to the end keeps the column where the left safe inset puts it (x = -inset, never 0)")
    func jumpToEndAfterRotationKeepsTheHorizontalOffset() async throws {
        let host = try Host(items: Self.rows(0..<200), stable: ChatViewModel.isStablePositionID)
        await host.settle()
        host.drag(by: -3000)
        await host.settle()
        // A phone turned to landscape: the window is wide and short, and the camera cutout side takes 62 pt of safe area.
        host.window?.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
        host.controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 62, bottom: 0, right: 0)
        host.window?.layoutIfNeeded()
        await host.settle()
        #expect(host.collection.adjustedContentInset.left >= 62, "the inset the rotation puts on the column")
        host.controller.jumpToBottom()
        #expect(await host.wait { abs(host.distance) < 1 }, "the jump did not reach the end: distance \(host.distance)")
        await host.settle()
        #expect(host.collection.contentOffset.x == -host.collection.adjustedContentInset.left, "offset x \(host.collection.contentOffset.x), inset \(host.collection.adjustedContentInset.left)")
        host.close()
    }
}
// swiftlint:enable line_length multiline_parameters
