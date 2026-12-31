import HermesCore
import HermesChat
import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A reasoning or tool row that opens or closes in the transcript collection: the row grows by its own measured height over
/// a spring, the rows under it slide with it, the rows above never move, and the end stays put while it is followed. Frames are
/// read from the presentation layer on every display link tick, so a change that lands in one frame fails.
@MainActor
@Suite("Transcript disclosure motion", .serialized)
struct DisclosureMotionTests {
    private static let insets = UIEdgeInsets(top: 116, left: 0, bottom: 134, right: 0)

    private static let longText = (1...6).map {
        "Step \($0): compare the retry policy of module \($0) with the bounded backoff and check what the tests cover before answering."
    }.joined(separator: "\n\n")

    /// What one display link tick saw: where each visible row was on screen (its presentation layer) and the offset.
    struct Frame {
        var time: CFTimeInterval
        var offset: CGFloat
        var rows: [String: CGRect]
    }

    @MainActor
    private final class Host {
        let state = TranscriptScrollState()
        let controller: TranscriptViewController
        var window: UIWindow?
        var input: TranscriptInput
        var expanded: Set<String> = []
        var rows: [ChatRow]
        var link: CADisplayLink?
        var frames: [Frame] = []

        init(rows: [ChatRow]) throws {
            self.rows = rows
            controller = TranscriptViewController(state: state, actions: Self.actions(toggle: { _ in }), pixel: 1.0 / 3)
            input = TranscriptInput(
                items: [], hasEarlier: false, sendCount: 0, sendKind: .message, replyStartID: nil, newestRequestRowID: nil,
                sideCardCount: 0,
                jump: nil, insets: DisclosureMotionTests.insets,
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
        }

        static func actions(toggle: @escaping (String) -> Void) -> ChatRowActions {
            ChatRowActions(
                toggle: toggle, openAttachment: { _, _ in }, retryMessage: { _ in }, retryTurn: {}, editMessage: { _ in },
                regenerate: { _ in }, answerApproval: { _, _ in }, dismissSide: { _ in }, branchTurn: { _ in }, turnText: { _ in "" },
                showArtifacts: { _ in }, retrySide: { _ in }, answerClarify: { _, _ in },
                images: MediaImageLoader(dashboard: FakeDashboard())
            )
        }

        func items() -> [TranscriptCellItem] {
            rows.map { row in
                let expansion: Set<String> = switch row {
                case let .reasoning(block): expanded.contains(block.id) ? [block.id] : []
                case let .tools(id, tools): expanded.intersection([id] + tools.map(\.id))
                case let .request(.approval(request)):
                    expanded.contains(RowPresentation.approvalMoreKey(request.id)) ? [RowPresentation.approvalMoreKey(request.id)] : []
                default: []
                }
                if case let .assistant(message) = row {
                    return TranscriptCellItem(
                        id: row.id, gap: 10,
                        content: .block(
                            messageID: message.id, block: MarkdownParser.parse(message.text).first, isStreaming: false,
                            isLast: false, fadesIn: false
                        )
                    )
                }
                return TranscriptCellItem(
                    id: row.id, gap: 10,
                    content: .row(row, expansion: expansion, isAnswering: false, offersRetry: false, animatesIn: false, canRewind: false)
                )
            }
        }

        /// The chat screen's side of a tap: the row's toggle flips the state and the screen pushes the new items.
        func push() {
            let toggle: (String) -> Void = { [weak self] id in
                guard let self else { return }
                if !expanded.insert(id).inserted { expanded.remove(id) }
                push()
            }
            input.items = items()
            controller.update(input, actions: Self.actions(toggle: toggle), toggleTurn: { _ in })
        }

        /// A tap on the disclosure `id` (the controller's wrapped toggle marks the update as animated).
        func tap(_ id: String) { controller.actions?.toggle(id) }

        var collection: UICollectionView { controller.collectionView }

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

        /// Polls `condition` until it holds or the timeout passes (the window is laid out between the checks).
        func wait(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                window?.layoutIfNeeded()
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }

        /// Keeps recording until the spring has finished: the presentation frame of row `id` has reached the height the
        /// layout holds for it and neither it nor the offset has changed for five ticks (a dropped frame under load only
        /// makes the wait longer). Returns `false` when that did not happen within the timeout, which only ends a wait for
        /// something that never comes: a cold iOS 26.5 runtime on CI drew nothing for more than 10 s.
        func settleMotion(of id: String, timeout: Duration = .seconds(60)) async -> Bool {
            await wait(timeout: timeout) {
                guard let target = controller.layout.frame(of: id)?.height, frames.count >= 5 else { return false }
                let tail = frames.suffix(5)
                guard tail.allSatisfy({ abs(($0.rows[id]?.height ?? .infinity) - target) < 0.5 }) else { return false }
                return Set(tail.map { $0.offset.rounded() }).count == 1
            }
        }

        /// Samples every display link tick until `stop()`.
        func record() {
            frames = []
            let target = LinkTarget { [weak self] in self?.sample() }
            let link = CADisplayLink(target: target, selector: #selector(LinkTarget.tick))
            link.add(to: .main, forMode: .common)
            self.link = link
            linkTarget = target
        }

        var linkTarget: LinkTarget?

        func stop() {
            link?.invalidate()
            link = nil
            linkTarget = nil
        }

        private func sample() {
            let view = collection
            let offset = view.layer.presentation()?.bounds.origin.y ?? view.contentOffset.y
            var rows: [String: CGRect] = [:]
            for cell in view.visibleCells {
                guard let path = view.indexPath(for: cell), path.item < input.items.count else { continue }
                let id = input.items[path.item].id
                let frame = cell.layer.presentation()?.frame ?? cell.frame
                rows[id] = CGRect(x: frame.minX, y: frame.minY - offset, width: frame.width, height: frame.height)
            }
            frames.append(Frame(time: CACurrentMediaTime(), offset: offset, rows: rows))
        }

        func close() {
            stop()
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }
    }

    private final class LinkTarget: NSObject {
        let onTick: () -> Void
        init(_ onTick: @escaping () -> Void) { self.onTick = onTick }
        @objc func tick() { onTick() }
    }

    private static func filler(_ range: Range<Int>) -> [ChatRow] {
        range.map { index in
            .assistant(AssistantMessage(
                id: "a\(index)",
                text: "Paragraph \(index). The migration finished without errors, the tests pass and the follow-up work is listed in the pull request description."
            ))
        }
    }

    private static func reasoningRows(before: Int, after: Int, text: String = longText) -> [ChatRow] {
        filler(0..<before) + [.reasoning(ReasoningBlock(id: "think", text: text))] + filler(100..<(100 + after))
    }

    private static func toolRows(before: Int, after: Int) -> [ChatRow] {
        let result = JSONValue.string((1...30).map { "line \($0): compiled core-\($0).swift, 0 warnings, 0 errors" }.joined(separator: "\n"))
        let tool = ToolActivity(
            id: "tool", name: "terminal", context: "make check", arguments: .object(["command": .string("make check")]),
            result: result, status: .succeeded
        )
        return filler(0..<before) + [.tools(id: "tools-tool", [tool])] + filler(100..<(100 + after))
    }

    /// What a recorded tap showed: the frames after it and the layout's heights around it.
    private struct Tap {
        var frames: [Frame]
        var baseline: Frame
        var before: CGFloat
        var after: CGFloat

        /// How long row `id` was seen on its way: from the first frame that left the old height to the last one that had not
        /// reached the new one. Frames the machine dropped only shorten this, so load does not make a quick spring look slow.
        func motionLength(_ id: String) -> CFTimeInterval {
            let heights = frames.compactMap { frame in frame.rows[id].map { (time: frame.time, height: $0.height) } }
            guard let first = heights.first(where: { abs($0.height - before) > 0.5 }),
                  let last = heights.last(where: { abs($0.height - after) > 0.5 })
            else { return 0 }
            return max(0, last.time - first.time)
        }

        func series(_ id: String) -> [CGFloat] { frames.compactMap { $0.rows[id]?.height } }

        func tops(_ id: String) -> [CGFloat] { frames.compactMap { $0.rows[id]?.minY } }

        func bottoms(_ id: String) -> [CGFloat] { frames.compactMap { $0.rows[id]?.maxY } }
    }

    /// Opens a chat of `rows`, scrolls `id` to `screenY` on the screen (nil: leaves the view at the end, following it),
    /// then records a tap on the disclosure `toggle`.
    private func tap(
        _ rows: [ChatRow], expanded: Set<String> = [], row id: String, atScreenY screenY: CGFloat? = 300, toggle: String
    ) async throws -> Tap {
        let host = try Host(rows: rows)
        host.expanded = expanded
        host.push()
        await host.settle()
        let layout = host.controller.layout
        if let screenY {
            host.controller.collectionView.forcedDragging = true
            host.controller.scrollViewWillBeginDragging(host.collection)
            host.collection.contentOffset.y = try #require(layout.frame(of: id)).minY - screenY
            host.controller.collectionView.forcedDragging = false
            await host.settle()
        }
        let before = try #require(layout.frame(of: id)).height
        host.record()
        #expect(await host.wait(timeout: .seconds(60)) { host.frames.count >= 3 }, "no display link tick was recorded")
        let baseline = try #require(host.frames.last)
        let count = host.frames.count
        host.tap(toggle)
        #expect(await host.settleMotion(of: id), "the row's spring never came to rest")
        host.stop()
        let after = try #require(layout.frame(of: id)).height
        let result = Tap(frames: Array(host.frames.dropFirst(count)), baseline: baseline, before: before, after: after)
        host.close()
        // The app's spring takes 0.25 s; the limit is what a reader would call slow.
        #expect(result.motionLength(id) < 1, "the row took \(result.motionLength(id)) s to reach its height")
        return result
    }

    /// `values` change over at least `steps` distinct positions, never step back, and end at `final`.
    private func expectSmooth(_ values: [CGFloat], rising: Bool, steps: Int = 3, final: CGFloat, _ what: String) {
        let distinct = Set(values.map { ($0 * 2).rounded() })
        #expect(distinct.count >= steps, "\(what) went through only \(distinct.count) values: \(values)")
        #expect(
            zip(values, values.dropFirst()).allSatisfy { rising ? $1 >= $0 - 0.5 : $1 <= $0 + 0.5 },
            "\(what) is not monotonic: \(values)"
        )
        #expect(abs((values.last ?? .infinity) - final) < 1, "\(what) ended at \(values.last ?? .nan), not \(final)")
    }

    @Test("a reasoning row mid-list grows over many frames, the rows above never move and the rows below slide with it")
    func expandsSmoothlyMidList() async throws {
        let result = try await tap(Self.reasoningRows(before: 30, after: 14), row: "think", toggle: "think")
        #expect(result.after > result.before + 100, "the row did not grow: \(result.before) → \(result.after)")
        expectSmooth(result.series("think"), rising: true, final: result.after, "the row's height")
        let aboveY = try #require(result.baseline.rows["a29"]?.minY)
        #expect(result.tops("a29").allSatisfy { abs($0 - aboveY) < 0.5 }, "the row above moved: \(result.tops("a29"))")
        let belowStart = try #require(result.baseline.rows["a100"]?.minY)
        expectSmooth(result.tops("a100"), rising: true, final: belowStart + result.after - result.before, "the row below")
    }

    @Test("a reasoning row mid-list shrinks over many frames, the rows above never move and the rows below slide up with it")
    func collapsesSmoothlyMidList() async throws {
        let result = try await tap(Self.reasoningRows(before: 30, after: 14), expanded: ["think"], row: "think", toggle: "think")
        #expect(result.after < result.before - 100, "the row did not shrink: \(result.before) → \(result.after)")
        expectSmooth(result.series("think"), rising: false, final: result.after, "the row's height")
        let aboveY = try #require(result.baseline.rows["a29"]?.minY)
        #expect(result.tops("a29").allSatisfy { abs($0 - aboveY) < 0.5 }, "the row above moved: \(result.tops("a29"))")
        let belowStart = try #require(result.baseline.rows["a100"]?.minY)
        expectSmooth(result.tops("a100"), rising: false, final: belowStart + result.after - result.before, "the row below")
    }

    @Test("a tool row mid-list opens and closes over many frames")
    func toolRowMidList() async throws {
        let rows = Self.toolRows(before: 30, after: 14)
        let open = try await tap(rows, row: "tools-tool", toggle: "tool")
        #expect(open.after > open.before + 100, "the tool did not grow: \(open.before) → \(open.after)")
        expectSmooth(open.series("tools-tool"), rising: true, final: open.after, "the tool's height")
        let aboveY = try #require(open.baseline.rows["a29"]?.minY)
        #expect(open.tops("a29").allSatisfy { abs($0 - aboveY) < 0.5 }, "the row above moved")
        let close = try await tap(rows, expanded: ["tool"], row: "tools-tool", toggle: "tool")
        expectSmooth(close.series("tools-tool"), rising: false, final: close.after, "the tool's height")
    }

    @Test("a short reasoning row opens smoothly too")
    func shortReasoning() async throws {
        let result = try await tap(
            Self.reasoningRows(before: 30, after: 14, text: "Check the retry policy first."), row: "think", toggle: "think"
        )
        #expect(result.after > result.before + 10)
        expectSmooth(result.series("think"), rising: true, steps: 3, final: result.after, "the row's height")
    }

    @Test("a row opened at the end while the end is followed keeps the end where it is")
    func opensAtTheEndWhileFollowing() async throws {
        let rows = Self.filler(0..<30) + [.reasoning(ReasoningBlock(id: "think", text: Self.longText))]
        let result = try await tap(rows, row: "think", atScreenY: nil, toggle: "think")
        #expect(result.after > result.before + 100)
        expectSmooth(result.series("think"), rising: true, final: result.after, "the row's height")
        let bottom = try #require(result.baseline.rows["think"]?.maxY)
        #expect(result.bottoms("think").allSatisfy { abs($0 - bottom) < 1 }, "the end moved: \(result.bottoms("think"))")
        expectSmooth(result.tops("think"), rising: false, final: bottom - result.after, "the row's top")
    }

    @Test("a row closed at the end while the end is followed keeps the end where it is")
    func closesAtTheEndWhileFollowing() async throws {
        let rows = Self.filler(0..<30) + [.reasoning(ReasoningBlock(id: "think", text: Self.longText))]
        let result = try await tap(rows, expanded: ["think"], row: "think", atScreenY: nil, toggle: "think")
        #expect(result.after < result.before - 100)
        expectSmooth(result.series("think"), rising: false, final: result.after, "the row's height")
        let bottom = try #require(result.baseline.rows["think"]?.maxY)
        #expect(result.bottoms("think").allSatisfy { abs($0 - bottom) < 1 }, "the end moved: \(result.bottoms("think"))")
    }

    // MARK: Approval card

    private static func approvalRows(before: Int, after: Int) -> (rows: [ChatRow], key: String) {
        var request = Fixture.approval(session: "rt")
        request.choices = [.once, .session, .always, .deny]
        let rows = filler(0..<before) + [.request(.approval(request))] + filler(100..<(100 + after))
        return (rows, RowPresentation.approvalMoreKey(request.id))
    }

    @Test("an approval card at the end grows over many frames with the end followed: the card's bottom stays, nothing is clipped")
    func approvalOpensAtTheEndWhileFollowing() async throws {
        let (rows, key) = Self.approvalRows(before: 30, after: 0)
        let id = try #require(rows.first { if case .request = $0 { true } else { false } }).id
        let result = try await tap(rows, row: id, atScreenY: nil, toggle: key)
        #expect(result.after > result.before + 40, "the card did not grow: \(result.before) → \(result.after)")
        expectSmooth(result.series(id), rising: true, final: result.after, "the card's height")
        let bottom = try #require(result.baseline.rows[id]?.maxY)
        #expect(result.bottoms(id).allSatisfy { abs($0 - bottom) < 1 }, "the end moved: \(result.bottoms(id))")
        expectSmooth(result.tops(id), rising: false, final: bottom - result.after, "the card's top")
    }

    @Test("an approval card mid-list opens and closes in place: the rows above never move, the rows below slide")
    func approvalMidList() async throws {
        let (rows, key) = Self.approvalRows(before: 30, after: 14)
        let id = try #require(rows.first { if case .request = $0 { true } else { false } }).id
        let open = try await tap(rows, row: id, toggle: key)
        #expect(open.after > open.before + 40, "the card did not grow: \(open.before) → \(open.after)")
        expectSmooth(open.series(id), rising: true, final: open.after, "the card's height")
        let aboveY = try #require(open.baseline.rows["a29"]?.minY)
        #expect(open.tops("a29").allSatisfy { abs($0 - aboveY) < 0.5 }, "the row above moved: \(open.tops("a29"))")
        let belowStart = try #require(open.baseline.rows["a100"]?.minY)
        expectSmooth(open.tops("a100"), rising: true, final: belowStart + open.after - open.before, "the row below")
        let close = try await tap(rows, expanded: [key], row: id, toggle: key)
        expectSmooth(close.series(id), rising: false, final: close.after, "the card's height")
    }
}

/// The rule that decides whether the view moves when a row changes its height (`TranscriptLayout.offsetAdjustment`).
@Suite("Transcript layout invalidation math")
struct TranscriptInvalidationTests {
    private func adjustment(top: CGFloat, height: CGFloat, delta: CGFloat, measured: Bool, visibleTop: CGFloat = 500) -> CGFloat {
        TranscriptLayout.offsetAdjustment(top: top, originalHeight: height, delta: delta, wasMeasured: measured, visibleTop: visibleTop)
    }

    @Test("a row that was measured and reaches into view grows below the reader: the view stays")
    func growsIntoView() {
        #expect(adjustment(top: 450, height: 100, delta: 300, measured: true) == 0)
        #expect(adjustment(top: 600, height: 100, delta: -50, measured: true) == 0)
    }

    @Test("a measured row wholly above the visible top moves the view by its change")
    func aboveView() {
        #expect(adjustment(top: 300, height: 200, delta: 120, measured: true) == 120)
        #expect(adjustment(top: 300, height: 200, delta: -80, measured: true) == -80)
    }

    @Test("a row measured for the first time that starts above the visible top moves the view, even if it reaches into view")
    func firstMeasurementAbove() {
        #expect(adjustment(top: 450, height: 100, delta: 40, measured: false) == 40)
        #expect(adjustment(top: 520, height: 100, delta: 40, measured: false) == 0)
    }
}
