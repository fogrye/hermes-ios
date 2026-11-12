import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// What the transcript keeps while cells are reused and the type size changes: a row that has appeared never fades in
/// again when the reader scrolls back to it, and a change of Dynamic Type keeps the row the reader looks at where it is.
@MainActor
@Suite("Transcript reuse", .serialized)
struct TranscriptReuseTests {
    private static let insets = UIEdgeInsets(top: 116, left: 0, bottom: 134, right: 0)

    @MainActor
    private final class Host {
        let state = TranscriptScrollState()
        let controller: TranscriptViewController
        var window: UIWindow?
        var input: TranscriptInput
        /// Every fill of a cell: the item and whether it may fade in.
        var filled: [(id: String, fades: Bool)] = []

        init(items: [TranscriptCellItem]) throws {
            controller = TranscriptViewController(state: state, actions: Self.actions(), pixel: 1.0 / 3)
            input = TranscriptInput(
                items: items, hasEarlier: false, sendCount: 0, sendKind: .message, replyStartID: nil, newestRequestRowID: nil,
                sideCardCount: 0,
                jump: nil, insets: TranscriptReuseTests.insets,
                environment: TranscriptEnvironment(
                    openURL: OpenURLAction { _ in .discarded }, showToast: ShowToastAction(), markdownMedia: nil,
                    markdownFiles: nil, chatFiles: nil, canvasResolver: nil
                )
            )
            controller.cellFilled = { [weak self] in self?.filled.append(($0, $1)) }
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

        func settle() async {
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(50))
                window?.layoutIfNeeded()
            }
        }

        /// Moves the view to `target` in steps of a few hundred points.
        func scroll(to target: CGFloat) async {
            for _ in 0..<300 where abs(collection.contentOffset.y - target) > 1 {
                let step = max(-400, min(400, target - collection.contentOffset.y))
                collection.contentOffset.y += step
                window?.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        func close() {
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }
    }

    private static func block(_ index: Int, fadesIn: Bool) -> TranscriptCellItem {
        TranscriptCellItem(
            id: "m#\(index)", gap: 10,
            content: .block(
                messageID: "m", block: MarkdownParser.parse(
                    "Paragraph \(index). The migration finished without errors, the tests pass and the follow-up work is listed in the pull request description."
                ).first,
                isStreaming: false, isLast: false, fadesIn: fadesIn
            )
        )
    }

    // MARK: Fade

    @Test("a row fades in the first time it is shown and never again when the reader scrolls away and back")
    func fadesOnce() async throws {
        // Every row is one that arrived after the chat loaded.
        let items = (0..<80).map { Self.block($0, fadesIn: true) }
        let host = try Host(items: items)
        await host.settle()
        #expect(!host.filled.isEmpty)
        #expect(host.filled.allSatisfy { $0.fades }, "rows shown for the first time fade in")
        let first = Set(host.filled.map { $0.id })

        // Far up and back to the end, the way a finger moves: cells that leave one edge are reused for rows entering the
        // other.
        host.controller.collectionView.forcedDragging = true
        host.controller.scrollViewWillBeginDragging(host.collection)
        host.filled.removeAll()
        await host.scroll(to: -host.collection.adjustedContentInset.top)
        host.controller.collectionView.forcedDragging = false
        await host.settle()
        let atTop = host.filled.map { $0.id }
        #expect(host.filled.contains { !first.contains($0.id) })
        #expect(host.filled.allSatisfy { $0.fades }, "rows shown for the first time fade in, also after scrolling")
        host.filled.removeAll()
        await host.scroll(to: host.collection.contentSize.height + host.collection.adjustedContentInset.bottom
            - host.collection.bounds.height)
        await host.settle()
        let back = host.filled.filter { first.contains($0.id) }
        #expect(!back.isEmpty, "the rows at the end were bound again (top was \(atTop))")
        #expect(back.allSatisfy { !$0.fades }, "rows that were already shown fade in again: \(back.filter { $0.fades }.map { $0.id })")
        // Rows of the middle that the reader had not seen before, on the way, did fade in; the top ones are shown again now.
        #expect(host.filled.filter { atTop.contains($0.id) }.allSatisfy { !$0.fades })
        host.close()
    }

    @Test("a reconfigure does not cut a fade short: the decision stays with the cell until it is bound to another row")
    func reconfigureKeepsTheDecision() async throws {
        var items = (0..<3).map { Self.block($0, fadesIn: true) }
        let host = try Host(items: items)
        await host.settle()
        host.filled.removeAll()
        items[2] = TranscriptCellItem(
            id: "m#2", gap: 10,
            content: .block(
                messageID: "m", block: MarkdownParser.parse("More text arrived in the same block.").first,
                isStreaming: true, isLast: true, fadesIn: true
            )
        )
        host.input.items = items
        host.controller.update(host.input, actions: Host.actions(), toggleTurn: { _ in })
        await host.settle()
        #expect(host.filled.map { $0.id } == ["m#2"])
        #expect(host.filled.allSatisfy { $0.fades }, "the streaming first block of a reply keeps its fade")
        host.close()
    }

    // MARK: Dynamic Type

    @Test("a change of the type size keeps the row the reader looks at where it is")
    func typeSizeKeepsThePlace() async throws {
        let items = (0..<200).map { Self.block($0, fadesIn: false) }
        let host = try Host(items: items)
        await host.settle()
        // The reader leaves the end and is somewhere in history.
        host.controller.collectionView.forcedDragging = true
        host.controller.scrollViewWillBeginDragging(host.collection)
        host.collection.contentOffset.y -= 4000
        host.controller.collectionView.forcedDragging = false
        await host.settle()
        // A row starts exactly at the top of what the reader sees (a partly visible first row would keep the rows below it
        // still instead, which is a different rule).
        let layout = host.controller.layout
        let anchor = "m#120"
        let top = try #require(layout.frame(of: anchor)).minY - host.collection.adjustedContentInset.top
        host.collection.contentOffset.y = top
        await host.settle()
        let before = try #require(layout.frame(of: anchor)).minY - host.collection.contentOffset.y

        host.controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        await host.settle()
        let after = try #require(layout.frame(of: anchor)).minY - host.collection.contentOffset.y
        #expect(abs(after - before) < 1, "the row moved from y=\(before) to y=\(after) when the type size changed")
        #expect(!host.state.isFollowing)

        host.controller.traitOverrides.preferredContentSizeCategory = .small
        await host.settle()
        let back = try #require(layout.frame(of: anchor)).minY - host.collection.contentOffset.y
        #expect(abs(back - before) < 1, "the row moved from y=\(before) to y=\(back) when the type size shrank")
        host.close()
    }
}
